#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
device=${1:?Specify the TLKM device identifier.}
output=${2:?Specify a new result directory.}
dry_run=${3:-}
if (( $# > 3 )) || [[ -n "$dry_run" && "$dry_run" != --dry-run ]]; then
    echo "Usage: run_sweep.sh DEVICE OUTPUT [--dry-run]" >&2
    exit 1
fi
runner=${ETHERNETFLOW_BENCH:-"$root/build/tapasco-control/debug/ethernetflow-bench"}
control=${ETHERNETFLOW_CTL:-"$root/build/tapasco-control/debug/ethernetflow-ctl"}
export ETHERNETFLOW_BENCH="$runner" ETHERNETFLOW_CTL="$control"
export ETHERNETFLOW_KEEP_GOING=1
if [[ ! -x "$runner" || ! -x "$control" || -e "$output" ]]; then
    echo "Both host binaries must exist and the result directory must be new." >&2
    exit 1
fi
IFS=, read -r -a fec_modes <<< "${SWEEP_FECS:-rs544}"
IFS=, read -r -a pause_modes <<< "${SWEEP_PAUSES:-3}"
IFS=, read -r -a rx_intervals <<< "${SWEEP_RX_INTERVALS:-2,4,8,16,64}"
groups=${SWEEP_GROUPS:-basic,extended,flow,settings,maximum,soak,continuous}
message_sizes=64,128,256,512,1024,2048,4096,8192,16384,32768,65536,131072,262144,524288,1048576
IFS=, read -r -a selected <<< "$groups"
expanded=()
for group in "${selected[@]}"; do
    case "$group" in
        functional) expanded+=(functional_basic extended flow settings functional_maximum) ;;
        performance) expanded+=(performance_basic performance_maximum) ;;
        basic|extended|flow|settings|maximum|soak|continuous) expanded+=("$group") ;;
        *) echo "Unknown sweep group: $group" >&2; exit 1 ;;
    esac
done
selected=("${expanded[@]}")
mkdir -p -- "$output"
output=$(cd -- "$output" && pwd)
printf 'fec,pause,test,exit_status,elapsed_seconds\n' > "$output/sweep_status.csv"
sha256sum "$runner" "$control" > "$output/host.sha256"
failures=0
finish() {
    local result=$?
    trap - EXIT
    if (( failures > 0 && result == 0 )); then result=1; fi
    printf 'groups=%s\ndry_run=%s\nfailed_cases=%s\nexit_status=%s\n' \
        "$groups" "${dry_run:-false}" "$failures" "$result" > "$output/result.txt"
    printf 'Sweep results: %s\nExit status: %s\n' "$output" "$result"
    exit "$result"
}
trap finish EXIT

run() {
    local name=$1 started=$SECONDS result=0
    shift
    printf '%q ' "$@" > "$directory/$name.command"
    printf '\n' >> "$directory/$name.command"
    "$@" 2>&1 | tee "$directory/$name.log" || result=$?
    printf '%s,%s,%s,%s,%s\n' "$fec" "$pause" "$name" "$result" "$((SECONDS - started))" >> "$output/sweep_status.csv"
    if (( result != 0 )); then failures=$((failures + 1)); fi
    if (( result == 3 || result == 101 || result >= 128 )); then
        printf 'The host may have left an active kernel, reload the image before another run.\n' > "$output/reload_required.txt"
        exit "$result"
    fi
    return "$result"
}

traffic() {
    local name=$1
    shift
    run "$name" "$runner" "$device" --ports 0,1,2,3 --csv "$directory/$name.csv" "${options[@]}" "${reuse[@]}" "$@"
}

for fec in "${fec_modes[@]}"; do
    for pause in "${pause_modes[@]}"; do
        case "$fec" in rs544|none) ;; *) echo "Invalid FEC mode." >&2; exit 1 ;; esac
        case "$pause" in off|global|[0-7]) ;; *) echo "Invalid pause mode." >&2; exit 1 ;; esac
        directory="$output/${fec}_pause_${pause}"
        mkdir -- "$directory"
        options=(--fec "$fec" --pause "$pause")
        reuse=()
        if [[ -n "$dry_run" ]]; then options+=(--dry-run); fi
        configuration=base
        limits=()
        case "${selected[0]}" in
            maximum|functional_maximum|performance_maximum|soak|continuous)
                configuration=maximum
                limits=(--max-frame 9596)
                ;;
        esac
        if ! traffic link --check-link "${limits[@]}"; then
            printf 'The requested link configuration failed, traffic cases were not run.\n' > "$directory/blocked.txt"
            if [[ -z "$dry_run" ]]; then
                for port in 0 1 2 3; do
                    "$control" "$device" "$port" diagnose >> "$directory/link-diagnostics.log" 2>&1 || :
                done
            fi
            continue
        fi
        for group in "${selected[@]}"; do
            target=base
            case "$group" in
                settings) target=custom ;;
                maximum|functional_maximum|performance_maximum|soak|continuous) target=maximum ;;
            esac
            if [[ "$target" != custom && "$configuration" != "$target" ]]; then
                limits=()
                if [[ "$target" == maximum ]]; then limits=(--max-frame 9596); fi
                reuse=()
                if ! traffic "${group}_initialize" --check-link "${limits[@]}"; then
                    printf 'The link configuration failed before group %s.\n' "$group" > "$directory/${group}_blocked.txt"
                    configuration=unknown
                    continue
                fi
            fi
            configuration=$target
            reuse=(--reuse-links)
            if [[ "$target" == custom ]]; then reuse=(); fi
            case "$group" in
                basic|functional_basic|performance_basic)
                    tests=unicast,bidir,sizes,oversize,depth,gaps,latency,messages,message_throughput
                    if [[ "$group" == functional_basic ]]; then tests=unicast,bidir,sizes,oversize,depth,gaps; fi
                    if [[ "$group" == performance_basic ]]; then tests=latency,messages,message_throughput; fi
                    run "$group" bash "$root/benchmarks/host/tapasco/run.sh" "$device" "$directory/$group" \
                        "$tests" "${options[@]}" "${reuse[@]}" || :
                    if [[ "$group" == functional_basic ]]; then
                        traffic acknowledgements --mode latency --sizes 64,1500 --messages 64,4096 --packets 16 || :
                    fi
                    ;;
                extended)
                    run extended bash "$root/benchmarks/host/tapasco/run_extended.sh" "$device" "$directory/extended" \
                        boundaries,pairs,filters,recovery "${options[@]}" "${reuse[@]}" || :
                    ;;
                flow)
                    expectation=--expect-pause
                    if [[ "$pause" == off ]]; then expectation=--expect-loss; fi
                    for interval in "${rx_intervals[@]}"; do
                        traffic "backpressure_$interval" --sizes 64,129,1500,9000 --packets 100000 \
                            --rx-interval "$interval" "$expectation" || :
                    done
                    for delay in 2000 10000 30000; do
                        traffic "late_receiver_$delay" --sizes 1500 --packets 100000 \
                            --rx-delay-ms "$delay" --timeout-ms 60000 "$expectation" || :
                    done
                    ;;
                settings)
                    traffic mac_and_filter --address 02:55:00:00:00:10 --filter off --broadcast off \
                        --all-groups on --groups 03:00:00:00:00:42 --sizes 64,1500,9000 || :
                    for timing in 65535:32767 4096:1024; do
                        args=()
                        if [[ "$pause" != off ]]; then args+=(--rx-interval 4 --expect-pause); fi
                        traffic "timing_${timing/:/_}" --pause-quanta "${timing%:*}" --pause-refresh "${timing#*:}" \
                            --sizes 1500,9000 --packets 100000 "${args[@]}" || :
                    done
                    traffic rx_limit --sizes 512 --rx-max-frame 516 || :
                    reuse=(--reuse-links)
                    traffic rx_oversize --sizes 513 --rx-max-frame 516 --expect-rx-oversize || :
                    ;;
                maximum|functional_maximum|performance_maximum)
                    if [[ "$group" != performance_maximum ]]; then
                    traffic maximum_frames --max-frame 9596 --sizes 9216,9217,9471,9472,9473,9595,9596 --packets 100000 || :
                    traffic beyond_maximum --max-frame 9596 --sizes 9597,9600 --packets 1000 --expect-oversize || :
                    fi
                    if [[ "$group" != functional_maximum ]]; then
                    traffic maximum_latency --max-frame 9596 --sizes 9596 --mode latency --packets 1000 || :
                    traffic maximum_messages --max-frame 9596 --sizes 9596 --mode latency --messages "$message_sizes" --packets 100 || :
                    for bytes in ${message_sizes//,/ }; do
                        traffic "maximum_throughput_$bytes" --max-frame 9596 --sizes 9596 \
                            --messages "$bytes" --packets "$((134217728 / bytes))" || :
                    done
                    fi
                    ;;
                soak)
                    traffic soak --max-frame 9596 --sizes 9596 --packets 100000000 --soak-seconds "${SOAK_SECONDS:-1800}" || :
                    ;;
                continuous)
                    traffic continuous_jumbo --max-frame 9596 --sizes 9596 --packets "${CONTINUOUS_PACKETS:-4294967295}" \
                        --timeout-ms "${CONTINUOUS_TIMEOUT_MS:-2700000}" || :
                    ;;
            esac
        done
    done
done
