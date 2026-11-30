const DCMAC_COLUMNS = [:mode, :port, :peer, :size, :packets, :message_bytes, :expected_frames, :tx_frames,
                       :rx_frames, :rx_frame_gbps, :rx_lost, :rx_payload_errors, :rx_header_errors,
                       :rx_length_errors, :rx_reordered, :rx_marked, :fec, :pause, :passed,
                       :fec_corrected_codewords, :fec_uncorrectable_codewords,
                       :rx_payload_gbps, :rx_messages_per_second, :latency_mean_ns]

function dcmac_utilization(directory, version, key)
    path = joinpath(directory, "reports", "utilization.txt")
    isfile(path) || return DataFrame()
    resources = Dict("CLB LUTs" => "LUT", "Registers" => "REG", "Block RAM Tile" => "BRAM",
                     "DSP Slices" => "DSP", "URAM" => "URAM")
    rows = NamedTuple[]
    seen = Set{String}()
    for line in eachline(path)
        startswith(line, "|") || continue
        cells = strip.(split(line, '|')[2:end-1])
        length(cells) == 6 && haskey(resources, cells[1]) && !(cells[1] in seen) || continue
        used = tryparse(Float64, replace(cells[2], "," => ""))
        available = tryparse(Float64, replace(cells[5], "," => ""))
        if !isnothing(used) && !isnothing(available) && available > 0
            push!(seen, cells[1])
            push!(rows, (dcmac=version, resource=resources[cells[1]],
                used=used, available=available, percent=100 * used / available, content_key=key))
        end
    end
    DataFrame(rows)
end

function load_dcmac_results(path)
    root = dirname(abspath(path))
    snapshot = read_json(path)
    data, statuses, resources, timing = DataFrame(), DataFrame(), DataFrame(), DataFrame()
    sources = NamedTuple[]
    for entry in snapshot["results"]
        kind = string(get(entry, "job_name", ""))
        startswith(kind, "dcmac-") || continue
        matrix = get(entry, "matrix", Dict{String, Any}())
        key = string(entry["content_key"])
        version = matrix_value(matrix, "DCMAC")
        directory = result_directory(root, entry; include_failed=true)
        state = result_state(entry)
        before = nrow(data)
        if !isnothing(directory) && kind == "dcmac-run"
            for (folder, _, files) in walkdir(directory), file in sort(files)
                endswith(file, ".csv") || continue
                csv = joinpath(folder, file)
                rows = CSV.read(csv, DataFrame)
                if file in ("sweep_status.csv", "suite_status.csv")
                    hasproperty(rows, :fec) || (rows.fec .= "rs544")
                    hasproperty(rows, :pause) || (rows.pause .= matrix_value(matrix, "PAUSE"))
                    rows.pause = string.(rows.pause)
                    rows.suite .= relpath(folder, directory)
                    rows.dcmac .= version
                    rows.profile .= matrix_value(matrix, "PROFILE")
                    rows.content_key .= key
                    rows.state .= state
                    append!(statuses, rows; cols=:union)
                elseif :passed in propertynames(rows)
                    absent = setdiff(DCMAC_COLUMNS, propertynames(rows))
                    isempty(absent) || error("DCMAC CSV $csv lacks $(join(absent, ", ")).")
                    rows.dcmac .= version
                    rows.toolchain .= matrix_value(matrix, "TOOLCHAIN")
                    rows.profile .= matrix_value(matrix, "PROFILE")
                    rows.test .= splitext(relpath(csv, joinpath(directory, "results")))[1]
                    rows.state .= state
                    rows.content_key .= key
                    rows.job_url .= job_url(entry)
                    rows.passed = lowercase.(string.(rows.passed)) .== "true"
                    append!(data, rows; cols=:union)
                end
            end
        elseif !isnothing(directory) && kind == "dcmac-build" && state == "success"
            append!(resources, dcmac_utilization(directory, version, key); cols=:union)
            report = joinpath(directory, "reports", "timing.txt")
            if isfile(report)
                lines = readlines(report)
                header = findfirst(line -> startswith(strip(line), "WNS(ns)"), lines)
                isnothing(header) && error("Missing design timing summary in $report.")
                values = parse.(Float64, split(lines[header + 2]))
                length(values) == 12 || error("Unexpected timing summary in $report.")
                push!(timing, (dcmac=version, setup_slack_ns=values[1], hold_slack_ns=values[5],
                    pulse_slack_ns=values[9], setup_failures=Int(values[3]), hold_failures=Int(values[7]),
                    pulse_failures=Int(values[11]), content_key=key); cols=:union)
            end
        end
        push!(sources, (kind=kind, dcmac=version, toolchain=matrix_value(matrix, "TOOLCHAIN"),
            profile=matrix_value(matrix, "PROFILE"), pause=matrix_value(matrix, "PAUSE"), state=state,
            measurements=nrow(data) - before, content_key=key, job_url=job_url(entry)))
    end
    (results=data, statuses=statuses, resources=resources, timing=timing, sources=DataFrame(sources))
end

function dcmac_summary(data)
    nrow(data) == 0 && return DataFrame()
    combine(groupby(data, [:dcmac, :profile, :test, :fec, :pause, :size, :message_bytes, :packets, :state])) do rows
        active = rows[(rows.expected_frames .> 0) .& ((rows.mode .!= "unicast") .| (rows.port .> rows.peer)), :]
        (ports=nrow(rows), expected=sum(active.expected_frames), received=sum(rows.rx_frames),
         lost=sum(rows.rx_lost), reordered=sum(rows.rx_reordered),
         errors=sum(rows.rx_header_errors) + sum(rows.rx_length_errors) + sum(rows.rx_payload_errors),
         marked=sum(rows.rx_marked), corrected=sum(rows.fec_corrected_codewords),
         uncorrectable=sum(rows.fec_uncorrectable_codewords), failed=count(.!rows.passed),
         minimum_gbps=nrow(active) == 0 ? NaN : minimum(active.rx_frame_gbps))
    end
end

function dcmac_section(test)
    name = basename(test)
    name in ("unicast", "bidir", "baseline", "mac_and_filter") && return :patterns
    (startswith(name, "ports_") || startswith(name, "filter_")) && return :patterns
    name in ("messages", "acknowledgements", "maximum_messages", "maximum_throughput") && return :throughput
    (startswith(name, "message_throughput") || startswith(name, "maximum_throughput_")) && return :throughput
    name in ("latency", "maximum_latency") && return :latency
    name in ("sizes", "boundaries", "oversize", "gaps", "rx_limit", "rx_oversize", "maximum_frames", "beyond_maximum") && return :sizes
    name == "depth" && return :depth
    any(prefix -> startswith(name, prefix), ("backpressure", "late_receiver", "timing_", "pfc", "pause", "nopause")) && return :flow
    startswith(name, "recovery_") && return :links
    (name == "soak" || startswith(name, "continuous")) && return :soak
    :other
end

function dcmac_section_rows(data, section)
    nrow(data) == 0 && return DataFrame()
    data[dcmac_section.(data.test) .== section, :]
end

# A successful performance case requires every participating port and its producing job to pass.
function dcmac_passed_rows(data)
    nrow(data) == 0 && return DataFrame()
    groups = groupby(data, [:content_key, :test, :size, :message_bytes, :packets])
    passing = [DataFrame(rows) for rows in groups if all(rows.passed) && all(rows.state .== "success")]
    isempty(passing) ? data[1:0, :] : vcat(passing...)
end

function dcmac_latency_summary(data; messages=false)
    rows = dcmac_passed_rows(data)
    nrow(rows) == 0 && return DataFrame()
    rows = rows[(rows.mode .== "latency") .& ((rows.message_bytes .> 0) .== messages) .& (rows.acks .> 0), :]
    nrow(rows) == 0 && return DataFrame()
    combine(groupby(rows, [:dcmac, :profile, :test, :fec, :pause, :size, :message_bytes])) do group
        mean_ns = sum(group.latency_mean_ns .* group.acks) / sum(group.acks)
        (topology="direct", ports=length(unique(group.port)), messages=sum(group.acks),
         min_ns=minimum(group.latency_min_ns), mean_ns=mean_ns, max_ns=maximum(group.latency_max_ns),
         gbps=messages ? first(group.message_bytes) * 8 / mean_ns : NaN)
    end
end

function dcmac_streaming_summary(data)
    rows = dcmac_passed_rows(data)
    nrow(rows) == 0 && return DataFrame()
    rows = rows[(rows.mode .== "bidir") .& (rows.message_bytes .> 0), :]
    nrow(rows) == 0 && return DataFrame()
    combine(groupby(rows, [:dcmac, :profile, :test, :fec, :pause, :size, :message_bytes]),
        :rx_payload_gbps => minimum => :minimum_payload_gbps,
        :rx_messages_per_second => minimum => :minimum_messages_per_second)
end
