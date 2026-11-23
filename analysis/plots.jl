using CairoMakie

# Categorical colors in a fixed order, a series keeps its color whatever else is on the plot.
const SERIES = ["#2a78d6", "#eb6834", "#1baf7a", "#eda100", "#e87ba4", "#008300", "#6250d6", "#e34948"]
const INK = "#52514e"
const MUTED = "#898781"
const GRID = "#e1e0d9"
# Only the tests that a plot colors by test take a slot.
const TEST_SLOT = Dict("unicast" => 1, "bidir" => 2, "multicast" => 3, "incast" => 4, "groups" => 5)
const RANK_SLOT = Dict(2 => 1, 3 => 2, 5 => 3, 6 => 4, 9 => 5)
# The path of a frame on every topology, a plot that colors by topology takes the slot of its order.
const TOPOLOGY_NAMES = Dict("switch" => "through the switch", "loopback" => "transceiver loopback",
                            "pair" => "between the ports of one card", "direct" => "point to point link")

test_color(test) = SERIES[get(TEST_SLOT, test, length(SERIES))]
rank_color(ranks) = SERIES[get(RANK_SLOT, ranks, length(SERIES))]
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

# Receiver throughput over the frame size with one series per topology against the line rate of that size.
# Only cases whose frames all arrived intact carry a throughput, the tables list the others.
function plot_throughput_over_size(summary)
    fig, ax = figure("Frame size [bytes]", "Receiver throughput [Gbit/s]", xscale=log2)
    size_ticks!(ax)
    sizes = sort(unique(summary.size))
    lines!(ax, sizes, line_rate.(sizes), color=MUTED, linewidth=1, label="line rate")
    for topology in TOPOLOGIES
        clean = (summary.topology .== topology) .& (summary.received .> 0) .& (summary.errors .== 0) .& (summary.bad_beats .== 0)
        data = sort(summary[clean, :], :size)
        nrow(data) == 0 && continue
        scatterlines!(ax, data.size, data.device_gbps_min, color=topology_color(topology), linewidth=2,
                      markersize=8, label=TOPOLOGY_NAMES[topology])
    end
    ylims!(ax, 0, 105)
    Legend(fig[1, 2], ax, framevisible=false)
    fig
end

# Share of frames that never arrived over the frame size with one series per rank count.
function plot_loss_over_size(summary)
    fig, ax = figure("Frame size [bytes]", "Frames not received [%]", xscale=log2)
    size_ticks!(ax)
    ranks = sort(unique(summary.ranks))
    for count in ranks
        data = sort(summary[summary.ranks .== count, :], :size)
        scatterlines!(ax, data.size, lost_percent(data), color=rank_color(count), linewidth=2,
                      markersize=8, label="$count ranks")
    end
    ylims!(ax, 0, max(5, 1.1 * maximum(lost_percent(summary))))
    length(ranks) > 1 && Legend(fig[1, 2], ax, framevisible=false)
    fig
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

# Lowest receiver throughput of every traffic pattern per rank count.
function plot_pattern_throughput(summary)
    data = summary[isfinite.(summary.device_gbps_min), :]
    fig, ax = figure("Ranks", "Receiver throughput [Gbit/s]")
    tests = sort(unique(data.label))
    ranks = sort(unique(data.ranks))
    barplot!(ax, [findfirst(==(r), ranks) for r in data.ranks], data.device_gbps_min,
             dodge=[findfirst(==(t), tests) for t in data.label], n_dodge=length(tests),
             color=[test_color(t) for t in data.label], gap=0.25, dodge_gap=0.05,
             strokecolor=:white, strokewidth=1)
    ax.xticks = (1:length(ranks), string.(ranks))
    ylims!(ax, 0, 105)
    length(tests) > 1 && Legend(fig[1, 2], [PolyElement(color=test_color(t)) for t in tests], tests,
                                 framevisible=false)
    fig
end

# The patterns of the throughput comparison.
const PATTERNS = ["unicast", "bidir", "incast", "multicast"]

# Lowest or summed receiver throughput of every pattern per frame size as grouped bars.
# With line rate marks a short line over each group marks the line rate of one port.
function plot_pattern_bars(summary, column, ylabel; line_rate_marks=false)
    data = summary[in.(summary.label, Ref(PATTERNS)) .& isfinite.(summary[!, column]), :]
    data = combine(groupby(data, [:label, :size]), column => minimum => :value)
    fig, ax = figure("Frame size [bytes]", ylabel)
    sizes = sort(unique(data.size))
    tests = [test for test in PATTERNS if test in data.label]
    barplot!(ax, [findfirst(==(s), sizes) for s in data.size], data.value,
             dodge=[findfirst(==(t), tests) for t in data.label], n_dodge=length(tests),
             color=[test_color(t) for t in data.label], gap=0.25, dodge_gap=0.05,
             strokecolor=:white, strokewidth=1)
    elements = Any[PolyElement(color=test_color(t)) for t in tests]
    names = copy(tests)
    if line_rate_marks
        for (index, size) in enumerate(sizes)
            lines!(ax, [index - 0.4, index + 0.4], fill(line_rate(size), 2), color=MUTED, linewidth=2)
        end
        push!(elements, LineElement(color=MUTED, linewidth=2))
        push!(names, "line rate of one port")
    end
    ax.xticks = (1:length(sizes), string.(sizes))
    ylims!(ax, 0, nothing)
    Legend(fig[1, 2], elements, names, framevisible=false)
    fig
end

plot_pattern_comparison(summary) =
    plot_pattern_bars(summary, :device_gbps_min, "Slowest receiving port [Gbit/s]", line_rate_marks=true)
plot_total_throughput(summary) = plot_pattern_bars(summary, :device_gbps_total, "All receiving ports together [Gbit/s]")

# Mean latency of single frames over the frame size with one series per topology.
function plot_latency_over_size(latency)
    fig, ax = figure("Frame size [bytes]", "Mean latency [µs]", xscale=log2)
    size_ticks!(ax)
    for topology in TOPOLOGIES
        data = sort(latency[latency.topology .== topology, :], :size)
        nrow(data) == 0 && continue
        scatterlines!(ax, data.size, data.mean_ns ./ 1000, color=topology_color(topology), linewidth=2, markersize=8,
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
function plot_messages(messages, topology, metric)
    latency = metric == :latency
    fig, ax = figure("Message payload", latency ? "Mean latency [µs]" : "Payload throughput [Gbit/s]", xscale=log2,
                     yscale=latency ? log10 : identity)
    ax.title = TOPOLOGY_NAMES[topology]
    ax.xticks = (MESSAGE_TICKS, MESSAGE_LABELS)
    data = messages[messages.topology .== topology, :]
    for (index, size) in enumerate(sort(unique(messages.size)))
        series = sort(data[data.size .== size, :], :message_bytes)
        nrow(series) == 0 && continue
        scatterlines!(ax, series.message_bytes, latency ? series.mean_ns ./ 1000 : series.gbps,
                      color=SERIES[min(index, length(SERIES))], linewidth=2, markersize=8, label="$size bytes")
    end
    latency || ylims!(ax, 0, 105)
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
