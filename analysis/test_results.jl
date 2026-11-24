using Test
include("results.jl")

const RESULT_HEADER = [string(c) for c in RESULT_COLUMNS]

function result_row(; rank=0, role="recv", size=1500, packets=1000, expected=1000, received=1000, lost=0,
                    stall=0, active=0, device=98.4, ok=1, oversize=0)
    values = Dict(
        "label" => "incast", "mode" => "incast", "ranks" => 3, "rank" => rank, "role" => role, "size" => size,
        "packets" => packets, "iterations" => 1, "expected_frames" => expected, "sent_frames" => packets,
        "send_stall_cycles" => stall, "send_active_cycles" => active, "send_timeout" => 0,
        "recv_frames" => received, "recv_bytes" => received * size, "foreign_frames" => 0,
        "header_errors" => 0, "payload_errors" => 0, "length_errors" => 0, "lost" => lost, "reordered" => 0,
        "recv_timeout" => 0, "host_elapsed_s" => 0.01, "host_gbps" => 50.0, "device_gbps" => device,
        "ok" => ok, "cmac_tx_good_packets" => packets, "cmac_rx_good_packets" => received,
        "cmac_rx_oversize" => oversize, "cmac_rx_toolong" => 0, "cmac_rx_bad_fcs" => 0,
        "cmac_rx_pause" => 0, "cmac_tx_pause" => 0, "cmac_rx_user_pause" => 0, "cmac_tx_user_pause" => 0,
    )
    join([string(values[column]) for column in RESULT_HEADER], ",")
end

function write_collection(directory; stale=true)
    run = joinpath(directory, "hw-run", "incast-3")
    mkpath(run)
    header = stale ? RESULT_HEADER[1:16] ∪ ["stale_frames"] ∪ RESULT_HEADER[17:end] : RESULT_HEADER
    rows = [
        result_row(rank=0, role="recv", expected=2000, received=1500, lost=500),
        result_row(rank=1, role="send", expected=0, received=0, stall=50, active=100, device=0.0),
        result_row(rank=2, role="send", expected=0, received=0, stall=25, active=100, device=0.0),
    ]
    stale && (rows = [replace(row, r"^((?:[^,]*,){16})" => s"\g<1>7,") for row in rows])
    open(joinpath(run, "results.csv"), "w") do io
        println(io, join(header, ","))
        foreach(row -> println(io, row), rows)
    end
    open(joinpath(run, "link.csv"), "w") do io
        println(io, join(string.(LINK_COLUMNS), ","))
        println(io, "0,0,1,1,0,0,0,0,0,0,0")
        println(io, "1,0,1,1,0,0,0,1,0,0,0")
    end
    snapshot = Dict(
        "schema" => "hpc-ci/result-set",
        "results" => [
            Dict("job_name" => "hw-run", "content_key" => "a", "producer" => Dict("job" => Dict("url" => "job-a")),
                 "matrix" => Dict("TEST" => "incast", "TOPOLOGY" => "switch", "RUN_RANKS" => "3", "SIZES" => "1500",
                                  "PKTS" => "1000", "ITERATIONS" => "1", "STRICT" => "1"),
                 "local" => Dict("kind" => "success", "result_path" => "hw-run/incast-3")),
            Dict("job_name" => "hw-run", "content_key" => "b",
                 "matrix" => Dict("TEST" => "soak", "TOPOLOGY" => "loopback", "RUN_RANKS" => "1", "STRICT" => "0"),
                 "local" => Dict("kind" => "unavailable", "result_path" => nothing)),
            Dict("job_name" => "emu-run", "content_key" => "c", "matrix" => Dict("MODE" => "bidir", "TOPOLOGY" => "pair"),
                 "local" => Dict("kind" => "success", "result_path" => "emu-run/bidir")),
            Dict("job_name" => "hw-build", "content_key" => "d", "matrix" => Dict(), "local" => nothing),
        ])
    path = joinpath(directory, "hpc-ci-results.json")
    write(path, JSON3.write(snapshot))
    path
end

@testset "Hardware results become rank rows, link rows and source rows with the topology of their matrix" begin
    mktempdir() do directory
        result = load_results(write_collection(directory))
        @test nrow(result.results) == 3
        @test result.results.topology == fill("switch", 3)
        @test all(result.results.strict)
        @test result.results.stale_frames == [7, 7, 7]
        @test result.results.job_url == fill("job-a", 3)
        @test nrow(result.links) == 2
        @test result.links.test == ["incast", "incast"] && result.links.topology == ["switch", "switch"]
        @test result.links.ranks == [3, 3]
        @test result.links.rx_remote_fault == [0, 1] && result.links.port == [0, 0]
        @test result.sources.kind == ["hw-run", "hw-run", "emu-run", "hw-build"]
        @test result.sources.test == ["incast", "soak", "bidir", "d"]
        @test result.sources.topology == ["switch", "loopback", "pair", ""]
        @test result.sources.state == ["success", "unavailable", "success", "unavailable"]
        @test result.sources.results == [true, false, false, false]
        @test nrow(result.resources) == 0
    end
end

@testset "A result CSV without the stale column loads with zero stale frames" begin
    mktempdir() do directory
        result = load_results(write_collection(directory, stale=false))
        @test result.results.stale_frames == [0, 0, 0]
    end
end

@testset "Filter results use one report label across case, link and source tables" begin
    for label in ("groups", "filter")
        mktempdir() do directory
            path = write_collection(directory)
            snapshot = read_json(path)
            snapshot["results"][1]["matrix"]["TEST"] = label
            write(path, JSON3.write(snapshot))
            csv = joinpath(directory, "hw-run", "incast-3", "results.csv")
            write(csv, replace(read(csv, String), "\nincast," => "\n$label,"))
            result = load_results(path)
            @test all(result.results.label .== "filter")
            @test all(result.links.test .== "filter")
            @test result.sources.test[1] == "filter"
            @test all(case_summary(result.results).label .== "filter")
        end
    end
end

@testset "A result CSV without latency columns loads without acknowledgements and with the payload of one frame per message" begin
    mktempdir() do directory
        result = load_results(write_collection(directory))
        @test result.results.acks == [0, 0, 0] && result.results.port == [0, 0, 0]
        @test all(isnan, result.results.latency_mean_ns)
        @test result.results.message_bytes == result.results.size .- 32 && result.results.message_frames == [1, 1, 1]
        @test nrow(latency_summary(result.results)) == 0 && nrow(message_summary(result.results)) == 0
    end
end

@testset "The latency summary weights the ports by their acknowledged frames per topology" begin
    results = DataFrame(label=["latency", "latency", "latency", "latency", "bidir", "messages"],
                        topology=["switch", "switch", "switch", "loopback", "switch", "switch"], ranks=[3, 3, 3, 1, 3, 3],
                        size=fill(64, 6), role=["both", "both", "recv", "both", "both", "both"],
                        acks=[100, 300, 0, 50, 0, 10], ack_timeout=zeros(Int, 6),
                        latency_min_ns=[900.0, 950.0, NaN, 400.0, NaN, 900.0],
                        latency_mean_ns=[1000.0, 1200.0, NaN, 500.0, NaN, 1000.0],
                        latency_max_ns=[2000.0, 1500.0, NaN, 600.0, NaN, 1100.0], ok=ones(Int, 6))
    summary = sort(latency_summary(results), :topology)
    @test summary.topology == ["loopback", "switch"]
    @test summary.ports == [1, 2] && summary.frames == [50, 400]
    @test summary.min_ns == [400.0, 900.0] && summary.max_ns == [600.0, 2000.0]
    @test summary.mean_ns[2] ≈ (100 * 1000 + 300 * 1200) / 400
    @test all(summary.ok) && summary.timeouts == [0, 0]
end

@testset "The message summary keeps every topology, frame size and payload with the payload bits over the mean latency" begin
    results = DataFrame(label=["messages", "messages", "messages", "messages", "latency"],
                        topology=["switch", "switch", "switch", "loopback", "switch"], ranks=[3, 3, 3, 1, 3],
                        size=[64, 64, 1500, 64, 64], message_bytes=[4096, 4096, 4096, 4096, 32],
                        message_frames=[128, 128, 3, 128, 1], role=fill("both", 5), acks=[10, 30, 40, 5, 100],
                        ack_timeout=zeros(Int, 5), latency_min_ns=[40000.0, 41000.0, 4000.0, 39000.0, 900.0],
                        latency_mean_ns=[40960.0, 40960.0, 4096.0, 40000.0, 1000.0],
                        latency_max_ns=[42000.0, 50000.0, 5000.0, 41000.0, 1100.0], ok=ones(Int, 5))
    summary = sort(message_summary(results), [:topology, :size])
    @test summary.topology == ["loopback", "switch", "switch"] && summary.size == [64, 64, 1500]
    @test summary.message_frames == [128, 128, 3] && summary.messages == [5, 40, 40] && summary.ports == [1, 2, 1]
    @test summary.max_ns == [41000.0, 50000.0, 5000.0]
    @test summary.gbps ≈ [4096 * 8 / 40000, 4096 * 8 / 40960, 4096 * 8 / 4096]
end

@testset "The case summary totals the receivers and keeps the worst sender stall" begin
    mktempdir() do directory
        summary = case_summary(load_results(write_collection(directory)).results)
        @test nrow(summary) == 1
        row = summary[1, :]
        @test row.senders == 2 && row.receivers == 1
        @test row.expected == 2000 && row.received == 1500 && row.lost == 500 && row.not_received == 500
        @test row.stale == 21 && row.errors == 0 && row.bad_beats == 0 && row.marked == 0 && row.foreign == 0
        @test row.device_gbps_min == 98.4 && row.device_gbps_total == 98.4 && row.stall_percent == 50.0
        @test row.strict && row.ok
        @test lost_percent(summary) == [25.0]
    end
end

@testset "The case summary splits the pause frames by direction and keeps the longest sender pause and paused share" begin
    mktempdir() do directory
        results = load_results(write_collection(directory)).results
        results.pause = fill(3, 3)
        results.clock_hz .= 300_000_000
        results.send_active_cycles = [0, 300_000_000, 125_000_000]
        results.cmac_tx_paused_cycles = [0, CMAC_CLOCK_HZ ÷ 2, CMAC_CLOCK_HZ ÷ 4]
        results.cmac_tx_user_pause = [5, 0, 0]
        results.cmac_rx_user_pause = [0, 4, 3]
        row = case_summary(results)[1, :]
        @test row.pause_mode == "priority 3"
        @test row.pause_sent == 5 && row.pause_received == 7
        @test row.paused_s ≈ 0.5 atol=1e-6
        @test row.paused_percent ≈ 60.0 atol=1e-3
    end
end

@testset "Sender throughput counts complete frame bytes over the active interval including stalls" begin
    row = (role="send", send_timeout=0, clock_hz=300_000_000, send_active_cycles=40_000,
           sent_frames=1000, message_frames=1, message_bytes=1468, size=1500)
    @test sender_gbps(row) == 90
    @test sender_gbps(merge(row, (send_active_cycles=80_000,))) == 45
    message = merge(row, (send_active_cycles=300, sent_frames=2, message_frames=2, message_bytes=2000))
    @test sender_gbps(message) ≈ 16.512
    @test sender_gbps(merge(message, (sent_frames=3,))) ≈ 28.512
    @test sender_gbps(merge(row, (role="both",))) == 90
    @test isnan(sender_gbps(merge(row, (role="recv",))))
    @test isnan(sender_gbps(merge(row, (clock_hz=NaN,))))
    @test isnan(sender_gbps(merge(row, (clock_hz=missing,))))
    @test isnan(sender_gbps(merge(row, (clock_hz=0,))))
    @test isnan(sender_gbps(merge(row, (send_active_cycles=0,))))
    @test isnan(sender_gbps(merge(row, (send_timeout=1,))))
    mktempdir() do directory
        results = load_results(write_collection(directory)).results
        @test all(isnan, results.send_gbps)
        results.clock_hz .= 300_000_000
        results.sent_frames = [0, 1000, 1000]
        results.send_active_cycles = [0, 40_000, 80_000]
        case = case_summary(results)[1, :]
        @test case.send_gbps_min == 45 && case.send_gbps_max == 90 && case.send_gbps_total == 135
    end
end

@testset "FEC totals include every monitored port and preserve unavailable counters" begin
    mktempdir() do directory
        results = load_results(write_collection(directory)).results
        row = case_summary(results)[1, :]
        @test all(ismissing, (row.fec_codewords, row.fec_corrected, row.fec_uncorrectable))
        results.cmac_rsfec_codewords = [1_000_000, 3_000_000, 6_000_000]
        results.cmac_rsfec_corrected = [1, 6, 3]
        results.cmac_rsfec_uncorrected = [0, 1, 1]
        row = case_summary(results)[1, :]
        @test row.fec_codewords == 10_000_000
        @test row.fec_corrected == 10 && row.fec_uncorrectable == 2
        @test codeword_ppm(row.fec_corrected, row.fec_codewords) == 1
        @test codeword_ppm(row.fec_uncorrectable, row.fec_codewords) == 0.2
        allowmissing!(results, :cmac_rsfec_corrected)
        results.cmac_rsfec_corrected[2] = missing
        @test ismissing(case_summary(results)[1, :fec_corrected])
        @test isnan(codeword_ppm(missing, 100))
        @test isnan(codeword_ppm(0, missing))
        @test isnan(codeword_ppm(0, 0))
    end
end

@testset "An empty result table summarizes to no cases" begin
    @test nrow(case_summary(DataFrame())) == 0
end

@testset "The line rate counts the wire overhead and pads a frame below 60 bytes" begin
    @test line_rate(1500) ≈ 98.425 atol=0.001
    @test line_rate(32) == line_rate(60)
    @test line_rate(61) > line_rate(60)
end

@testset "A hardware image becomes resource rows per compute unit with the kernel region totals and the core submodules" begin
    mktempdir() do directory
        build = joinpath(directory, "hw-build", "default")
        mkpath(build)
        units = [Dict("name" => name, "kernel" => kernel, "slr" => "SLR2",
                      "resources" => Dict("LUT" => lut, "REG" => 2 * lut, "BRAM" => 1.5, "DSP" => 0, "URAM" => 0))
                 for (name, kernel, lut) in [("ethernet_flow_0", "ethernet_flow_0", 100), ("ethernet_flow_1", "ethernet_flow_1", 300),
                                             ("eth_send_0", "eth_send", 50)]]
        cell(path, depth, own, lut) = Dict("path" => path, "module" => "m", "depth" => depth, "own" => own,
                                           "resources" => Dict("LUT" => lut, "REG" => 0, "BRAM" => 0, "DSP" => 0, "URAM" => 0))
        units[1]["hierarchy"] = [cell("", 0, false, 100), cell("", 1, true, 10), cell("io", 1, false, 90),
                                 cell("io", 2, true, 30), cell("io/rx_fifo", 2, false, 60)]
        write(joinpath(build, "kernel-resources.json"), JSON3.write(Dict("schema_version" => 1, "design_state" => "routed",
            "available" => Dict("LUT" => 1000, "REG" => 2000, "BRAM" => 10, "DSP" => 0, "URAM" => 960),
            "compute_units" => units)))
        snapshot = Dict("schema" => "hpc-ci/result-set", "results" => [
            Dict("job_name" => "hw-build", "content_key" => "e", "matrix" => Dict{String, Any}(),
                 "local" => Dict("kind" => "success", "result_path" => "hw-build/default"))])
        path = joinpath(directory, "hpc-ci-results.json")
        write(path, JSON3.write(snapshot))
        result = load_results(path)
        @test nrow(result.resources) == 3 * length(RESOURCE_TYPES)
        @test sort(unique(result.resources.kernel)) == ["eth_send", "ethernet_flow"]
        @test result.sources.test == ["e"] && result.sources.results == [true]
        @test result.submodules.submodule == ["all", "(own)", "io", "io/(own)", "io/rx_fifo"]
        @test result.submodules.compute_unit == fill("ethernet_flow_0", 5) && result.submodules.LUT[end] == 60
        lut = resource_summary(result.resources)[1, :]
        @test lut.resource == "LUT" && lut.kernels == 450 && lut.ethernet_flow == 400
        @test lut.ethernet_flow_percent == 40.0
        @test isnan(resource_summary(result.resources)[end, :].kernels_percent)
    end
end

@testset "The core timing keeps the worst paths per clock role with the highest clock of a path within one clock" begin
    mktempdir() do directory
        build = joinpath(directory, "hw-build", "default")
        mkpath(build)
        resources = Dict("LUT" => 1, "REG" => 1, "BRAM" => 0, "DSP" => 0, "URAM" => 0)
        path(scope, check, start, stop, requirement, slack) = Dict("scope" => scope, "check" => check, "start_clock" => start,
            "end_clock" => stop, "requirement_ns" => requirement, "slack_ns" => slack, "logic_levels" => 3,
            "startpoint" => "a/C", "endpoint" => "b/D")
        core = Dict("name" => "ethernet_flow_0", "kernel" => "ethernet_flow_0", "slr" => "SLR2", "resources" => resources,
            "timing" => Dict("clocks" => [Dict("role" => "kernel", "clock" => "clk_kernel", "period_ns" => 3.0),
                                          Dict("role" => "mac_tx", "clock" => "txoutclk", "period_ns" => 3.103)],
                             "paths" => [path("inside", "setup", "clk_kernel", "clk_kernel", 3.0, 0.5),
                                         path("inside", "setup", "clk_kernel", "txoutclk", 2.0, 1.0),
                                         path("tx_axis", "hold", "clk_shell", "clk_kernel", 0.0, 0.02)]),
            "crossings" => [Dict("severity" => "Info", "source_clock" => "clk_kernel", "destination_clock" => "txoutclk",
                                 "type" => "Safe", "exceptions" => "Max Delay Datap Only", "endpoints" => 120)])
        write(joinpath(build, "kernel-resources.json"), JSON3.write(Dict("schema_version" => 1, "design_state" => "routed",
            "available" => resources, "compute_units" => [core])))
        snapshot = Dict("schema" => "hpc-ci/result-set", "results" => [
            Dict("job_name" => "hw-build", "content_key" => "e", "matrix" => Dict{String, Any}(),
                 "local" => Dict("kind" => "success", "result_path" => "hw-build/default"))])
        file = joinpath(directory, "hpc-ci-results.json")
        write(file, JSON3.write(snapshot))
        result = load_results(file)
        @test result.timing.scope == ["inside", "inside", "tx_axis"]
        @test result.timing.end_clock == ["kernel clock", "MAC transmit clock", "kernel clock"]
        @test result.timing.start_clock[3] == "clk_shell"
        @test result.timing.max_mhz[1] == 400.0 && all(isnan, result.timing.max_mhz[2:3])
        @test result.crossings.destination_clock == ["MAC transmit clock"] && result.crossings.endpoints == [120]
    end
end

@testset "A result path outside the collection is rejected" begin
    mktempdir() do directory
        mkpath(joinpath(directory, "collection"))
        result = Dict("local" => Dict("kind" => "success", "result_path" => ".."))
        @test_throws ErrorException result_directory(joinpath(directory, "collection"), result)
    end
end
