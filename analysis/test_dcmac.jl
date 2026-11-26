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
