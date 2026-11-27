using Test
include("results.jl")
include("dcmac.jl")

@testset "DCMAC collection retains failed measurements and missing jobs" begin
    mktempdir() do root
        entries = []
        for state in ["success", "failure", "unavailable"]
            directory = joinpath(root, state)
            mkpath(joinpath(directory, "results", "rs544_pause_3"))
            values = Dict(column => 0 for column in DCMAC_COLUMNS)
            row = merge(Dict{Symbol, Any}(values), Dict(:mode => "bidir", :size => 9596, :packets => 4294967295,
                :expected_frames => 4294967295, :rx_frames => 4294967295, :tx_frames => 4294967295,
                :rx_frame_gbps => 199.4, :passed => state == "success", :fec => "rs544", :pause => 3))
            CSV.write(joinpath(directory, "results", "rs544_pause_3", "continuous.csv"), DataFrame([row]))
            CSV.write(joinpath(directory, "results", "sweep_status.csv"),
                DataFrame(fec=["rs544"], pause=[3], test=["continuous"], exit_status=[state == "success" ? 0 : 1],
                          elapsed_seconds=[1700]))
            push!(entries, Dict("job_name" => "dcmac-run", "content_key" => state,
                "matrix" => Dict("DCMAC" => "3.0", "TOOLCHAIN" => "2025.1", "PROFILE" => "continuous", "PAUSE" => "3"),
                "local" => Dict("kind" => state, "result_path" => state == "unavailable" ? nothing : state)))
        end
        path = joinpath(root, "hpc-ci-results.json")
        write(path, JSON3.write(Dict("schema" => "hpc-ci/result-set", "results" => entries)))
        result = load_dcmac_results(path)
        @test nrow(result.sources) == 3
        @test nrow(result.results) == 2
        @test nrow(result.statuses) == 2
        @test sum(result.results.passed) == 1
        @test sort(result.sources.measurements) == [0, 1, 1]
        summary = dcmac_summary(result.results)
        @test all(summary.received .== 4294967295)
        @test sum(summary.failed) == 1
        @test all(summary.minimum_gbps .== 199.4)
    end
end

@testset "DCMAC performance separates acknowledgement timing from streaming rates" begin
    base = (dcmac="3.0", profile="performance", test="messages", content_key="performance", state="success",
        fec="rs544", pause=3, size=1500, message_bytes=1024, packets=4, mode="latency", port=0,
        passed=true, acks=1, latency_min_ns=80.0, latency_mean_ns=100.0, latency_max_ns=120.0,
        rx_payload_gbps=90.0, rx_messages_per_second=2e6)
    rows = DataFrame([
        base,
        merge(base, (port=1, acks=3, latency_min_ns=250.0, latency_mean_ns=300.0, latency_max_ns=350.0)),
        merge(base, (test="message_throughput_1024", mode="bidir", acks=0)),
        merge(base, (test="message_throughput_1024", mode="bidir", acks=0, port=1,
            rx_payload_gbps=80.0, rx_messages_per_second=1e6)),
        merge(base, (size=9000, passed=false)),
        merge(base, (size=9000, port=1)),
        merge(base, (content_key="failed-job", size=9596, state="failure")),
        merge(base, (test="latency", message_bytes=0)),
    ])
    messages = dcmac_latency_summary(rows; messages=true)
    @test nrow(messages) == 1
    @test only(messages.ports) == 2
    @test only(messages.messages) == 4
    @test only(messages.mean_ns) == 250.0
    @test only(messages.min_ns) == 80.0
    @test only(messages.max_ns) == 350.0
    @test only(messages.gbps) ≈ 1024 * 8 / 250
    streaming = dcmac_streaming_summary(rows)
    @test nrow(streaming) == 1
    @test only(streaming.minimum_payload_gbps) == 80.0
    @test only(streaming.minimum_messages_per_second) == 1e6
    frames = dcmac_latency_summary(rows)
    @test nrow(frames) == 1
    @test only(frames.mean_ns) == 100.0
    @test nrow(dcmac_latency_summary(DataFrame())) == 0
    @test nrow(dcmac_streaming_summary(DataFrame())) == 0
end

@testset "DCMAC unicast delivery counts only receiving ports" begin
    base = merge(Dict{Symbol, Any}(column => 0 for column in DCMAC_COLUMNS),
        Dict(:dcmac => "3.0", :profile => "functional", :test => "unicast", :state => "success",
            :mode => "unicast", :fec => "rs544", :pause => 3, :passed => true, :size => 1500,
            :expected_frames => 10000, :packets => 10000))
    rows = DataFrame([merge(base, Dict(:port => port, :peer => xor(port, 2),
        :rx_frames => port > xor(port, 2) ? 10000 : 0,
        :rx_frame_gbps => port > xor(port, 2) ? 190.0 : 0.0)) for port in 0:3])
    cases = dcmac_summary(rows)
    @test only(cases.expected) == 20000
    @test only(cases.received) == 20000
    @test only(cases.minimum_gbps) == 190.0
    @test only(cases.failed) == 0
end
