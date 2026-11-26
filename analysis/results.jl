using CSV
using DataFrames
using JSON3

# Columns every result CSV must carry, the stale frame column is optional.
const RESULT_COLUMNS = [
    :label, :mode, :ranks, :rank, :role, :size, :packets, :iterations, :expected_frames,
    :sent_frames, :send_stall_cycles, :send_active_cycles, :send_timeout, :recv_frames, :recv_bytes,
    :foreign_frames, :header_errors, :payload_errors, :length_errors, :lost, :reordered, :recv_timeout,
    :host_elapsed_s, :host_gbps, :device_gbps, :ok, :cmac_tx_good_packets, :cmac_rx_good_packets,
    :cmac_rx_oversize, :cmac_rx_toolong, :cmac_rx_bad_fcs, :cmac_rx_pause, :cmac_tx_pause,
    :cmac_rx_user_pause, :cmac_tx_user_pause,
]
const LINK_COLUMNS = [
    :rank, :rs_fec, :rx_status, :rx_aligned, :rx_misaligned, :rx_aligned_err, :rx_hi_ber,
    :rx_remote_fault, :rx_local_fault, :rx_got_signal_os, :tx_local_fault,
]
# Older result CSVs lack these columns, the loader fills them with these values and a message with the payload of one frame.
const OPTIONAL_COLUMNS = [
    :stale_frames => 0, :port => 0, :acks => 0, :ack_timeout => 0, :message_frames => 1,
    :latency_min_ns => NaN, :latency_mean_ns => NaN, :latency_max_ns => NaN,
    :clock_hz => NaN, :pause => "", :rx_interval => 1, :recv_marked => 0, :cmac_tx_oversize => 0,
    :cmac_tx_foreign_source => 0, :cmac_rx_dropped => 0, :cmac_tx_paused_cycles => 0, :cmac_pause_requests => 0,
    :cmac_pause_inflight_max => 0,
    :cmac_rsfec_codewords => missing, :cmac_rsfec_corrected => missing, :cmac_rsfec_uncorrected => missing,
]
# One case is one burst configuration of one test on one topology.
const CASE = [:label, :topology, :ranks, :size, :message_bytes, :packets, :iterations, :pause]
# The topologies of the matrix in the order of the plots and tables.
const TOPOLOGIES = ["switch", "loopback", "pair", "direct"]
# The flow control tests in the order of their chapter, slow or late receivers with and without pause.
const FLOW_TESTS = ["pause", "pfc", "nopause", "pfc_incast", "late_receiver"]
# Preamble, start of frame, frame check sequence and the inter frame gap.
const WIRE_OVERHEAD_BYTES = 24
# The pause logic counts paused cycles on the transmit clock of the 100G CMAC.
const CMAC_CLOCK_HZ = 322_265_625
# The in flight counter counts beats of the 512 bit receive stream.
const STREAM_BYTES = 64
const PADDED_FRAME_BYTES = 60
# The Ethernet and benchmark headers in front of the payload of every frame.
const HEADER_BYTES = 32
const RESOURCE_TYPES = ["LUT", "REG", "BRAM", "URAM", "DSP"]

read_json(path) = JSON3.read(read(path, String), Dict{String, Any})
test_label(label) = label == "groups" ? "filter" : label

# The share of 100 Gbit/s that frames of one size can carry, a frame below 60 bytes travels and counts with its padding.
function line_rate(size)
    bytes = max(size, PADDED_FRAME_BYTES)
    100 * bytes / (bytes + WIRE_OVERHEAD_BYTES)
end

receiver(role) = role in ("recv", "both")
sender(role) = role in ("send", "both")

# Sender timing spans the first through last accepted beat and includes stalls between them.
# Complete messages include their shorter final frame, any remaining complete frames use the configured size.
function sender_gbps(row)
    (!sender(row.role) || row.send_timeout != 0 || ismissing(row.clock_hz) ||
     !isfinite(row.clock_hz) || row.clock_hz <= 0 || row.send_active_cycles <= 0) && return NaN
    messages, remaining = divrem(row.sent_frames, row.message_frames)
    bytes = messages * (row.message_bytes + row.message_frames * HEADER_BYTES) + remaining * row.size
    bytes * 8.0 * row.clock_hz / row.send_active_cycles / 1e9
end

# The pause setting of a rank is off, global or the priority of priority flow control.
function pause_name(value)
    text = string(value)
    text in ("", "off", "global") ? text : "priority $text"
end

# A result directory must stay inside the collection.
function result_directory(root, result; include_failed=false)
    local_result = get(result, "local", nothing)
    local_result isa AbstractDict || return nothing
    state = get(local_result, "kind", "")
    (state == "success" || (include_failed && state == "failure")) || return nothing
    path = get(local_result, "result_path", nothing)
    isnothing(path) && return nothing
    directory = realpath(joinpath(root, path))
    relative = relpath(directory, root)
    (relative == ".." || startswith(relative, "../") || relative == ".") && error("Result directory escapes the collection.")
    directory
end

function matrix_value(matrix, key, default="")
    value = get(matrix, key, default)
    isnothing(value) ? default : string(value)
end

function job_url(result)
    producer = get(result, "producer", nothing)
    producer isa AbstractDict || return ""
    job = get(producer, "job", nothing)
    job isa AbstractDict ? string(get(job, "url", "")) : ""
end

function result_state(result)
    local_result = get(result, "local", nothing)
    local_result isa AbstractDict ? string(get(local_result, "kind", "unavailable")) : "unavailable"
end

function case_rows(path, matrix, url, key)
    data = CSV.read(path, DataFrame)
    nrow(data) > 0 || error("Empty result CSV $path.")
    absent = setdiff(RESULT_COLUMNS, propertynames(data))
    isempty(absent) || error("Result CSV $path lacks $(join(absent, ", ")).")
    for (column, value) in OPTIONAL_COLUMNS
        hasproperty(data, column) || (data[!, column] = fill(value, nrow(data)))
    end
    hasproperty(data, :message_bytes) || (data.message_bytes = data.size .- HEADER_BYTES)
    data.label = test_label.(data.label)
    data.send_gbps = sender_gbps.(eachrow(data))
    data.topology .= matrix_value(matrix, "TOPOLOGY")
    data.strict .= matrix_value(matrix, "STRICT", "0") == "1"
    data.job_url .= url
    data.content_key .= key
    data
end

function link_rows(path, matrix, url, key)
    data = CSV.read(path, DataFrame)
    absent = setdiff(LINK_COLUMNS, propertynames(data))
    isempty(absent) || error("Link CSV $path lacks $(join(absent, ", ")).")
    hasproperty(data, :port) || (data.port = zeros(Int, nrow(data)))
    data.test .= test_label(matrix_value(matrix, "TEST"))
    data.topology .= matrix_value(matrix, "TOPOLOGY")
    data.ranks .= parse(Int, matrix_value(matrix, "RUN_RANKS", "0"))
    data.job_url .= url
    data.content_key .= key
    data
end

matrix_text(matrix) = join(["$key=$(matrix_value(matrix, key))" for key in sort(collect(keys(matrix)))], " ")

# A hardware image without build parameters goes by its content key.
image_name(matrix, key) = isempty(matrix) ? key : matrix_text(matrix)

# The kernel of a compute unit without the port number of the EthernetFlow cores.
kernel_family(kernel) = replace(kernel, r"_[0-9]+$" => "")

# Routed utilization of every compute unit of a hardware image and the resources the shell leaves to the kernels.
function resource_rows(path, image)
    data = read_json(path)
    get(data, "schema_version", 0) == 1 && get(data, "design_state", "") == "routed" ||
        error("Expected routed kernel utilization in $path.")
    available = data["available"]
    DataFrame([
        (image=image, compute_unit=unit["name"], kernel=kernel_family(unit["kernel"]), slr=unit["slr"],
         resource=resource, used=Float64(unit["resources"][resource]), available=Float64(available[resource]))
        for unit in data["compute_units"] for resource in RESOURCE_TYPES
    ])
end

# Submodules of the EthernetFlow cores in the order of the hierarchical utilization report of the implementation.
# A row in parentheses counts the logic of its level outside the submodules below it.
function submodule_rows(path, image)
    rows = NamedTuple[]
    for unit in read_json(path)["compute_units"], row in get(unit, "hierarchy", [])
        name = row["depth"] == 0 ? "all" : row["own"] ? join(filter(!isempty, [row["path"], "(own)"]), "/") : row["path"]
        push!(rows, merge((image=image, compute_unit=unit["name"], submodule=name, hdl_module=row["module"], depth=row["depth"]),
                          (; (Symbol(resource) => Float64(row["resources"][resource]) for resource in RESOURCE_TYPES)...)))
    end
    DataFrame(rows)
end

# The clocks of an EthernetFlow core by the roles of the route hook, a clock outside the core keeps its name.
const CLOCK_ROLES = Dict("kernel" => "kernel clock", "mac_tx" => "MAC transmit clock", "mac_rx" => "MAC receive clock",
                         "init" => "free running clock")

clock_names(unit) = Dict(clock["clock"] => get(CLOCK_ROLES, clock["role"], clock["role"]) for clock in unit["timing"]["clocks"])

# The worst setup and hold path per clock inside every EthernetFlow core and through each of its interfaces.
# A path within one clock still meets every clock whose period is at least its requirement minus its slack.
function timing_rows(path, image)
    rows = NamedTuple[]
    for unit in read_json(path)["compute_units"]
        haskey(unit, "timing") || continue
        names = clock_names(unit)
        for row in unit["timing"]["paths"]
            requirement = something(row["requirement_ns"], NaN)
            slack = something(row["slack_ns"], NaN)
            one_clock = row["check"] == "setup" && row["start_clock"] == row["end_clock"] && requirement > slack
            push!(rows, (image=image, compute_unit=unit["name"], scope=row["scope"], check=row["check"],
                         start_clock=get(names, row["start_clock"], row["start_clock"]),
                         end_clock=get(names, row["end_clock"], row["end_clock"]),
                         requirement_ns=requirement, slack_ns=slack, max_mhz=one_clock ? 1000 / (requirement - slack) : NaN,
                         logic_levels=something(row["logic_levels"], missing),
                         startpoint=row["startpoint"], endpoint=row["endpoint"]))
        end
    end
    DataFrame(rows)
end

# Clock domain crossings of every EthernetFlow core per severity and clock pair.
function crossing_rows(path, image)
    rows = NamedTuple[]
    for unit in read_json(path)["compute_units"]
        haskey(unit, "crossings") || continue
        names = haskey(unit, "timing") ? clock_names(unit) : Dict{String, String}()
        for row in unit["crossings"]
            push!(rows, (image=image, compute_unit=unit["name"], severity=row["severity"],
                         source_clock=get(names, row["source_clock"], row["source_clock"]),
                         destination_clock=get(names, row["destination_clock"], row["destination_clock"]),
                         type=row["type"], exceptions=row["exceptions"], endpoints=row["endpoints"]))
        end
    end
    DataFrame(rows)
end

# Hardware results become rank rows, link rows and resource rows, every indexed result becomes a source row.
function load_results(path)
    root = dirname(abspath(path))
    snapshot = read_json(path)
    get(snapshot, "schema", "") == "hpc-ci/result-set" || error("Expected a collected HPC result set.")
    results = DataFrame()
    links = DataFrame()
    resources = DataFrame()
    submodules = DataFrame()
    timing = DataFrame()
    crossings = DataFrame()
    sources = NamedTuple[]
    for result in snapshot["results"]
        kind = string(get(result, "job_name", ""))
        kind in ("hw-build", "hw-run", "emu-run") || continue
        matrix = get(result, "matrix", Dict{String, Any}())
        key = string(get(result, "content_key", ""))
        url = job_url(result)
        directory = kind == "emu-run" ? nothing : result_directory(root, result)
        if kind == "hw-build"
            resource_file = isnothing(directory) ? "" : joinpath(directory, "kernel-resources.json")
            has_resources = isfile(resource_file)
            if has_resources
                append!(resources, resource_rows(resource_file, image_name(matrix, key)), cols=:union)
                append!(submodules, submodule_rows(resource_file, image_name(matrix, key)), cols=:union)
                append!(timing, timing_rows(resource_file, image_name(matrix, key)), cols=:union)
                append!(crossings, crossing_rows(resource_file, image_name(matrix, key)), cols=:union)
            end
            push!(sources, (kind=kind, test=image_name(matrix, key), topology="", ranks="", sizes="", messages="", packets="",
                            iterations="", strict="", state=result_state(result), results=has_resources, links=false,
                            job_url=url))
            continue
        end
        result_file = isnothing(directory) ? "" : joinpath(directory, "results.csv")
        link_file = isnothing(directory) ? "" : joinpath(directory, "link.csv")
        has_results = isfile(result_file)
        has_links = isfile(link_file)
        has_results && append!(results, case_rows(result_file, matrix, url, key), cols=:union)
        has_links && append!(links, link_rows(link_file, matrix, url, key), cols=:union)
        push!(sources, (
            kind=kind, test=test_label(matrix_value(matrix, kind == "hw-run" ? "TEST" : "MODE")), topology=matrix_value(matrix, "TOPOLOGY"),
            ranks=matrix_value(matrix, "RUN_RANKS"), sizes=matrix_value(matrix, "SIZES"),
            messages=matrix_value(matrix, "MESSAGES"), packets=matrix_value(matrix, "PKTS"), iterations=matrix_value(matrix, "ITERATIONS"),
            strict=matrix_value(matrix, "STRICT"), state=result_state(result),
            results=has_results, links=has_links, job_url=url))
    end
    (results=results, links=links, resources=resources, submodules=submodules, timing=timing, crossings=crossings,
     sources=DataFrame(sources))
end

# One row per case with the receiver totals, the worst sender stall and pause and the CMAC counters.
# Header and length errors count frames, payload errors count beats whose data differs from the pattern.
# The paused share compares the paused time of the MAC with the active time of the send kernel.
# Without a pause request the RX FIFO can stay above its threshold, so the in flight data only counts with requests.
function case_summary(results)
    nrow(results) == 0 && return DataFrame()
    combine(groupby(results, CASE)) do rows
        rx = rows[receiver.(rows.role), :]
        active = rx[rx.recv_frames .> 0, :]
        tx = rows[sender.(rows.role) .& (rows.send_active_cycles .> 0), :]
        send_rates = sender_gbps.(eachrow(tx))
        paused_s = tx.cmac_tx_paused_cycles ./ CMAC_CLOCK_HZ
        active_s = tx.send_active_cycles ./ tx.clock_hz
        (
            senders=count(sender.(rows.role)), receivers=nrow(rx),
            expected=sum(rx.expected_frames), received=sum(rx.recv_frames),
            not_received=sum(rx.expected_frames) - sum(rx.recv_frames), lost=sum(rx.lost),
            reordered=sum(rx.reordered), errors=sum(rx.header_errors) + sum(rx.length_errors),
            bad_beats=sum(rx.payload_errors), marked=sum(rx.recv_marked),
            foreign=sum(rx.foreign_frames), stale=sum(rows.stale_frames),
            timeouts=sum(rows.send_timeout) + sum(rows.recv_timeout),
            device_gbps_min=nrow(active) == 0 ? NaN : minimum(active.device_gbps),
            device_gbps_max=nrow(active) == 0 ? NaN : maximum(active.device_gbps),
            device_gbps_total=nrow(active) == 0 ? NaN : sum(active.device_gbps),
            send_gbps_min=isempty(send_rates) ? NaN : minimum(send_rates),
            send_gbps_max=isempty(send_rates) ? NaN : maximum(send_rates),
            send_gbps_total=isempty(send_rates) ? NaN : sum(send_rates),
            host_gbps_min=nrow(active) == 0 ? NaN : minimum(active.host_gbps),
            stall_percent=nrow(tx) == 0 ? NaN : maximum(100 .* tx.send_stall_cycles ./ tx.send_active_cycles),
            pause_mode=join(unique(pause_name.(rows.pause)), "+"), rx_interval=maximum(rows.rx_interval),
            pause_sent=sum(rows.cmac_tx_pause) + sum(rows.cmac_tx_user_pause),
            pause_received=sum(rows.cmac_rx_pause) + sum(rows.cmac_rx_user_pause),
            pause_requests=sum(rows.cmac_pause_requests),
            inflight_kb=sum(rows.cmac_pause_requests) == 0 ? NaN : maximum(rows.cmac_pause_inflight_max) * STREAM_BYTES / 1000,
            paused_s=nrow(tx) == 0 ? NaN : maximum(paused_s),
            paused_percent=nrow(tx) == 0 ? NaN : maximum(100 .* paused_s ./ active_s),
            dropped=sum(rows.cmac_rx_dropped), bad_fcs=sum(rows.cmac_rx_bad_fcs),
            oversize=sum(rows.cmac_rx_oversize) + sum(rows.cmac_rx_toolong), tx_oversize=sum(rows.cmac_tx_oversize),
            tx_foreign_source=sum(rows.cmac_tx_foreign_source),
            fec_codewords=sum(rows.cmac_rsfec_codewords), fec_corrected=sum(rows.cmac_rsfec_corrected),
            fec_uncorrectable=sum(rows.cmac_rsfec_uncorrected),
            strict=any(rows.strict), ok=all(rows.ok .== 1), job_url=first(rows.job_url),
        )
    end
end

# The acknowledged frames or messages of one test per sending port.
acknowledged_rows(results, test) = results[(results.label .== test) .& sender.(results.role) .& (results.acks .> 0), :]

# Latency over the senders of all ports, the mean weights every port by its acknowledged messages.
function latency_statistics(group)
    (
        ports=nrow(group), messages=sum(group.acks),
        min_ns=minimum(group.latency_min_ns),
        mean_ns=sum(group.latency_mean_ns .* group.acks) / sum(group.acks),
        max_ns=maximum(group.latency_max_ns),
        timeouts=sum(group.ack_timeout), ok=all(group.ok .== 1),
    )
end

# One row per topology and frame size of the single frame latency test.
function latency_summary(results)
    nrow(results) == 0 && return DataFrame()
    rows = acknowledged_rows(results, "latency")
    nrow(rows) == 0 && return DataFrame()
    rename!(combine(latency_statistics, groupby(rows, [:topology, :ranks, :size])), :messages => :frames)
end

# One row per topology, frame size and message payload of the message test, the throughput carries the payload bits in the mean latency.
function message_summary(results)
    nrow(results) == 0 && return DataFrame()
    rows = acknowledged_rows(results, "messages")
    nrow(rows) == 0 && return DataFrame()
    summary = combine(latency_statistics, groupby(rows, [:topology, :ranks, :size, :message_bytes, :message_frames]))
    summary.gbps = summary.message_bytes .* 8 ./ summary.mean_ns
    summary
end

# The kernel counts a lost frame only when a later frame arrives, so the share uses the frames that never arrived.
lost_percent(summary) = 100 .* summary.not_received ./ max.(summary.expected, 1)

# FEC counters include idle traffic, the denominator is codewords rather than Ethernet frames.
codeword_ppm(count, total) = ismissing(count) || ismissing(total) || total == 0 ? NaN : 1e6 * count / total

function integrity_text(summary)
    frames = "**$(sum(summary.expected)) expected frames**, $(sum(summary.not_received)) not received, " *
             "$(sum(summary.errors)) header or length errors, $(sum(summary.bad_beats)) bad payload beats, " *
             "$(sum(summary.marked)) MAC marked frames and $(sum(summary.bad_fcs)) bad checksum frames."
    codewords = sum(summary.fec_codewords)
    corrected = sum(summary.fec_corrected)
    uncorrectable = sum(summary.fec_uncorrectable)
    fec = any(ismissing, (codewords, corrected, uncorrectable)) ?
          "FEC counters are unavailable for some collected ports." :
          "**$corrected corrected and $uncorrectable uncorrectable FEC codewords** out of $codewords observed."
    frames * "\n\n" * fec
end

# Use of all compute units and of the EthernetFlow cores per image and resource against the resources left to the kernels.
function resource_summary(resources)
    nrow(resources) == 0 && return DataFrame()
    combine(groupby(resources, [:image, :resource], sort=false)) do rows
        available = first(rows.available)
        cores = sum(rows.used[rows.kernel .== "ethernet_flow"]; init=0.0)
        (available=available, kernels=sum(rows.used), kernels_percent=share(sum(rows.used), available),
         ethernet_flow=cores, ethernet_flow_percent=share(cores, available))
    end
end

share(used, available) = available > 0 ? 100 * used / available : NaN
# Resource counts are whole numbers except half block RAMs.
count_value(x) = isinteger(x) ? Int(x) : x
round2(x) = isnan(x) ? NaN : round(x, digits=2)
round3(x) = isnan(x) ? NaN : round(x, digits=3)
round1(x) = isnan(x) ? NaN : round(x, digits=1)

# Tables render every row and cell without the DataFrame summary and type rows, folded below a title line.
function table(df, title; open=false)
    io = IOBuffer()
    print(io, open ? "<details open>" : "<details>", "<summary>", title, " (", nrow(df), " rows)</summary>")
    print(io, "<div style=\"overflow-x: auto\">")
    show(IOContext(io, :limit => false), MIME("text/html"), df; summary=false, eltypes=false)
    print(io, "</div></details>")
    HTML(String(take!(io)))
end
