using CairoMakie

# Categorical colors in a fixed order, a series keeps its color whatever else is on the plot.
const SERIES = ["#2a78d6", "#eb6834", "#1baf7a", "#eda100", "#e87ba4", "#008300", "#6250d6", "#e34948"]
const INK = "#52514e"
const MUTED = "#898781"
const GRID = "#e1e0d9"
const TEST_SLOT = Dict("unicast" => 1, "bidir" => 2, "multicast" => 3, "incast" => 4, "direct" => 5,
                       "sizes" => 6, "depth" => 7, "soak" => 8)
const RANK_SLOT = Dict(2 => 1, 3 => 2, 5 => 3, 6 => 4, 9 => 5)

test_color(test) = SERIES[get(TEST_SLOT, test, length(SERIES))]
rank_color(ranks) = SERIES[get(RANK_SLOT, ranks, length(SERIES))]

function figure(xlabel, ylabel; xscale=identity)
    fig = Figure(size=(850, 440), fontsize=14, backgroundcolor=:white)
    ax = Axis(fig[1, 1]; xlabel, ylabel, xscale,
              xgridcolor=GRID, ygridcolor=GRID, xlabelcolor=INK, ylabelcolor=INK,
              xticklabelcolor=INK, yticklabelcolor=INK, topspinevisible=false, rightspinevisible=false,
              leftspinecolor=MUTED, bottomspinecolor=MUTED)
    fig, ax
end

function size_ticks!(ax)
    ax.xticks = ([64, 256, 1024, 4096, 16384], ["64", "256", "1024", "4096", "16384"])
end

# Receiver throughput of every test over the frame size against the line rate of that size.
# Only cases whose frames all arrived intact carry a throughput, the tables list the others.
function plot_throughput_over_size(summary)
    fig, ax = figure("Frame size [bytes]", "Receiver throughput [Gbit/s]", xscale=log2)
    size_ticks!(ax)
    sizes = sort(unique(summary.size))
    lines!(ax, sizes, line_rate.(sizes), color=MUTED, linewidth=1, label="line rate")
    for test in sort(unique(summary.label))
        clean = (summary.label .== test) .& (summary.received .> 0) .& (summary.errors .== 0)
        data = sort(summary[clean, :], :size)
        nrow(data) == 0 && continue
        scatterlines!(ax, data.size, data.device_gbps_min, color=test_color(test), linewidth=2,
                      markersize=8, label=test)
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

# The patterns of the throughput comparison, the latency series and the names their legends show.
const PATTERNS = ["unicast", "bidir", "incast", "multicast"]
const LATENCY_NAMES = Dict("latency" => "through the switch", "loop_latency" => "transceiver loopback")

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

# Mean latency of single frames over the frame size, through the switch and through the transceiver loopback.
function plot_latency_over_size(latency)
    fig, ax = figure("Frame size [bytes]", "Mean latency [µs]", xscale=log2)
    size_ticks!(ax)
    for (index, test) in enumerate(LATENCY_TESTS)
        data = sort(latency[latency.label .== test, :], :size)
        nrow(data) == 0 && continue
        scatterlines!(ax, data.size, data.mean_ns ./ 1000, color=SERIES[index], linewidth=2, markersize=8,
                      label=LATENCY_NAMES[test])
    end
    ylims!(ax, 0, nothing)
    Legend(fig[1, 2], ax, framevisible=false)
    fig
end
