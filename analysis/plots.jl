using CairoMakie

# Categorical colors in a fixed order, a series keeps its color whatever else is on the plot.
const SERIES = ["#2a78d6", "#eb6834", "#1baf7a", "#eda100", "#e87ba4", "#008300", "#6250d6", "#e34948"]
const INK = "#52514e"
const MUTED = "#898781"
const GRID = "#e1e0d9"
# The path of a frame on every topology, a plot that colors by topology takes the slot of its order.
const TOPOLOGY_NAMES = Dict("switch" => "through the switch", "loopback" => "transceiver loopback",
                            "pair" => "between the ports of one card", "direct" => "point to point link")

topology_color(topology) = SERIES[something(findfirst(==(topology), TOPOLOGIES), length(SERIES))]

function figure(xlabel, ylabel; xscale=identity, yscale=identity)
    fig = Figure(size=(850, 440), fontsize=14, backgroundcolor=:white)
    ax = Axis(fig[1, 1]; xlabel, ylabel, xscale, yscale,
              xgridcolor=GRID, ygridcolor=GRID, xlabelcolor=INK, ylabelcolor=INK,
              xticklabelcolor=INK, yticklabelcolor=INK, topspinevisible=false, rightspinevisible=false,
              leftspinecolor=MUTED, bottomspinecolor=MUTED)
    fig, ax
end

function size_ticks!(ax)
    ax.xticks = ([32, 64, 256, 1024, 4096, 16384], ["32", "64", "256", "1024", "4096", "16384"])
end

# Share of frames that never arrived over the burst depth with one series per frame size.
function plot_loss_over_depth(summary)
    fig, ax = figure("Frames per burst", "Frames not received [%]", xscale=log10)
    sizes = sort(unique(summary.size))
    for (index, size) in enumerate(sizes)
        data = sort(summary[summary.size .== size, :], :packets)
        scatterlines!(ax, data.packets .* data.iterations, lost_percent(data),
                      color=SERIES[min(index, length(SERIES))], linewidth=2, markersize=8,
                      label="$size bytes")
    end
    ylims!(ax, 0, max(5, 1.1 * maximum(lost_percent(summary))))
    length(sizes) > 1 && Legend(fig[1, 2], ax, framevisible=false)
    fig
end

# FEC rates compare different burst lengths using all observed codewords, including idle traffic.
function plot_fec_over_depth(summary)
    fig, ax = figure("Frames per burst", "FEC codewords [per million observed]", xscale=log10)
    highest = 0.0
    plotted = false
    for (index, size) in enumerate(sort(unique(summary.size)))
        data = sort(summary[summary.size .== size, :], :packets)
        for (column, name, style, marker) in ((:fec_corrected, "corrected", :solid, :circle),
                                            (:fec_uncorrectable, "uncorrectable", :dash, :xcross))
            rates = codeword_ppm.(data[!, column], data.fec_codewords)
            finite = filter(isfinite, rates)
            isempty(finite) && continue
            plotted = true
            highest = max(highest, maximum(finite))
            scatterlines!(ax, data.packets .* data.iterations, rates, color=SERIES[min(index, length(SERIES))],
                          linewidth=2, markersize=8, linestyle=style, marker=marker, label="$size bytes, $name")
        end
    end
    ylims!(ax, 0, max(1, 1.1 * highest))
    plotted && Legend(fig[1, 2], ax, framevisible=false)
    fig
end

# The traffic patterns in the order of their plots.
const PATTERNS = ["unicast", "bidir", "incast", "multicast", "filter"]

# Bars show minimum sender and receiver throughput per port and frame size across collected cases, including receivers with no frames.
# Each card has two ports, their rank and port numbers fix the colors across patterns.
function plot_pattern_ports(results, pattern)
    patterns = results[in.(results.label, Ref(PATTERNS)) .& (results.topology .== "switch"), :]
    patterns.send_gbps = sender_gbps.(eachrow(patterns))
    rates = filter(isfinite, vcat(patterns.send_gbps, patterns.device_gbps))
    ymax = max(105, 1.05 * maximum(rates; init=0.0))
    data = patterns[(patterns.label .== pattern) .& (sender.(patterns.role) .| receiver.(patterns.role)), :]
    fig = Figure(size=(850, 440), fontsize=14, backgroundcolor=:white)
    sizes = sort(unique(data.size))
    ports = sort(unique(collect(zip(data.ranks, data.rank, data.port))))
    port_color(rank, port) = SERIES[mod1(2 * rank + port + 1, length(SERIES))]
    for (index, (title, role, column)) in enumerate((("Sender", sender, :send_gbps), ("Receiver", receiver, :device_gbps)))
        ax = Axis(fig[1, index]; title, xlabel="Frame size [bytes]", ylabel=index == 1 ? "Throughput [Gbit/s]" : "",
                  xgridcolor=GRID, ygridcolor=GRID, xlabelcolor=INK, ylabelcolor=INK,
                  xticklabelcolor=INK, yticklabelcolor=INK, topspinevisible=false, rightspinevisible=false,
                  leftspinecolor=MUTED, bottomspinecolor=MUTED)
        ylims!(ax, 0, ymax)
        ax.xticks = (1:length(sizes), string.(sizes))
        isempty(sizes) || xlims!(ax, 0.5, length(sizes) + 0.5)
        side = data[role.(data.role), :]
        if nrow(side) > 0
            side = combine(groupby(side, [:ranks, :rank, :port, :size]), column => minimum => :gbps)
            side = side[isfinite.(side.gbps), :]
        end
        if nrow(side) == 0
            text!(ax, 0.5, 0.5; text="No measurements", space=:relative, align=(:center, :center), color=MUTED)
        else
            side_ports = sort(unique(collect(zip(side.ranks, side.rank, side.port))))
            barplot!(ax, [findfirst(==(s), sizes) for s in side.size], side.gbps,
                     dodge=[findfirst(==(port), side_ports) for port in zip(side.ranks, side.rank, side.port)],
                     n_dodge=length(side_ports), color=[port_color(rank, port) for (rank, port) in zip(side.rank, side.port)],
                     gap=0.25, dodge_gap=0.05, strokecolor=:white, strokewidth=1,
                     bar_labels=[iszero(value) ? "0" : "" for value in side.gbps])
        end
        for (position, size) in enumerate(sizes)
            lines!(ax, [position - 0.4, position + 0.4], fill(line_rate(size), 2), color=MUTED, linewidth=2)
        end
    end
    elements = Any[PolyElement(color=port_color(rank, port)) for (_, rank, port) in ports]
    names = [length(unique(data.ranks)) > 1 ? "$ranks ranks, rank $rank, port $port" : "Rank $rank, port $port"
             for (ranks, rank, port) in ports]
    push!(elements, LineElement(color=MUTED, linewidth=2))
    push!(names, "Line rate")
    Legend(fig[2, 1:2], elements, names, framevisible=false, orientation=:horizontal, nbanks=2)
    fig
end

# Mean latency of single frames over the frame size, whiskers span the observed minimum and maximum across ports.
function plot_latency_over_size(latency; title="")
    fig, ax = figure("Frame size [bytes]", "Mean latency [µs]", xscale=log2)
    ax.title = title
    size_ticks!(ax)
    for topology in TOPOLOGIES
        data = sort(latency[latency.topology .== topology, :], :size)
        nrow(data) == 0 && continue
        rangebars!(ax, data.size, data.min_ns ./ 1000, data.max_ns ./ 1000,
                   color=topology_color(topology), linewidth=1.5, whiskerwidth=12)
        scatterlines!(ax, data.size, data.mean_ns ./ 1000, color=topology_color(topology), linewidth=2, markersize=6,
                      label=TOPOLOGY_NAMES[topology])
    end
    ylims!(ax, 0, nothing)
    Legend(fig[1, 2], ax, framevisible=false)
    fig
end

const MESSAGE_TICKS = [64, 256, 1024, 4096, 16384, 65536, 262144, 1048576]
const MESSAGE_LABELS = ["64 B", "256 B", "1 KiB", "4 KiB", "16 KiB", "64 KiB", "256 KiB", "1 MiB"]

# Mean latency or throughput of the acknowledged messages on one topology over the message size with one series per frame size.
# Every frame size keeps its color across the topologies of the summary.
# A message that fits one frame is a single frame, so the series of the larger frame sizes coincide there.
function plot_messages(messages, topology, metric; title=TOPOLOGY_NAMES[topology], limit_gbps=105)
    latency = metric == :latency
    fig, ax = figure("Message payload", latency ? "Mean latency [µs]" : "Payload throughput [Gbit/s]", xscale=log2,
                     yscale=latency ? log10 : identity)
    ax.title = title
    ax.xticks = (MESSAGE_TICKS, MESSAGE_LABELS)
    data = messages[messages.topology .== topology, :]
    for (index, size) in enumerate(sort(unique(messages.size)))
        series = sort(data[data.size .== size, :], :message_bytes)
        nrow(series) == 0 && continue
        scatterlines!(ax, series.message_bytes, latency ? series.mean_ns ./ 1000 : series.gbps,
                      color=SERIES[min(index, length(SERIES))], linewidth=2, markersize=8, label="$size bytes")
    end
    latency || ylims!(ax, 0, limit_gbps)
    Legend(fig[1, 2], ax, "Frame size", framevisible=false)
    fig
end

plot_message_latency(messages, topology) = plot_messages(messages, topology, :latency)
plot_message_throughput(messages, topology) = plot_messages(messages, topology, :throughput)

# Longest paused share of a sender per flow control test and topology as grouped bars with one bar per frame size.
# The groups follow the order of the rows, cases without flow control never pause and the tables list them.
function plot_paused_share(flow)
    data = flow[isfinite.(flow.paused_percent) .& (flow.pause_mode .!= "off"), :]
    fig, ax = figure("Test and topology", "Sender paused [% of its active time]")
    names = data.label .* " " .* data.topology
    tests = unique(names)
    sizes = sort(unique(data.size))
    size_color(size) = SERIES[min(findfirst(==(size), sizes), length(SERIES))]
    barplot!(ax, [findfirst(==(t), tests) for t in names], data.paused_percent,
             dodge=[findfirst(==(s), sizes) for s in data.size], n_dodge=length(sizes),
             color=[size_color(s) for s in data.size], gap=0.25, dodge_gap=0.05,
             strokecolor=:white, strokewidth=1)
    ax.xticks = (1:length(tests), tests)
    ax.xticklabelrotation = pi / 6
    ylims!(ax, 0, 105)
    Legend(fig[1, 2], [PolyElement(color=size_color(s)) for s in sizes], ["$s bytes" for s in sizes],
           framevisible=false)
    fig
end

# The kernels in a fixed order, the EthernetFlow cores first.
const KERNEL_ORDER = ["ethernet_flow", "eth_recv", "eth_send"]
kernel_color(kernel) = SERIES[something(findfirst(==(kernel), KERNEL_ORDER), length(SERIES))]

# Mean use of one compute unit of every kernel per resource against the resources the shell leaves to the kernels.
function plot_resources(resources; title="")
    data = combine(groupby(resources, [:kernel, :resource]),
                   [:used, :available] => ((used, available) -> share(sum(used) / length(used), first(available))) => :percent)
    data = data[isfinite.(data.percent), :]
    kernels = vcat([k for k in KERNEL_ORDER if k in data.kernel], sort(setdiff(unique(data.kernel), KERNEL_ORDER)))
    fig, ax = figure("Resource", "One compute unit [% of the kernel region]")
    ax.title = title
    barplot!(ax, [findfirst(==(r), RESOURCE_TYPES) for r in data.resource], data.percent,
             dodge=[findfirst(==(k), kernels) for k in data.kernel], n_dodge=length(kernels),
             color=[kernel_color(k) for k in data.kernel], gap=0.25, dodge_gap=0.05,
             strokecolor=:white, strokewidth=1)
    ax.xticks = (1:length(RESOURCE_TYPES), RESOURCE_TYPES)
    ylims!(ax, 0, nothing)
    Legend(fig[1, 2], [PolyElement(color=kernel_color(k)) for k in kernels], kernels, framevisible=false)
    fig
end
