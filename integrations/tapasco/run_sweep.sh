#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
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
IFS=, read -r -a fec_modes <<< "${SWEEP_FECS:-rs544,none}"
IFS=, read -r -a pause_modes <<< "${SWEEP_PAUSES:-off,3}"
groups=${SWEEP_GROUPS:-basic,extended,flow,settings,maximum,soak,continuous}
IFS=, read -r -a selected <<< "$groups"
for group in "${selected[@]}"; do
    case "$group" in
        basic|extended|flow|settings|maximum|soak|continuous) ;;
        *) echo "Unknown sweep group: $group" >&2; exit 1 ;;
    esac
done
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
    run "$name" "$runner" "$device" --ports 0,1,2,3 --csv "$directory/$name.csv" "${options[@]}" "$@"
}

for fec in "${fec_modes[@]}"; do
    for pause in "${pause_modes[@]}"; do
        case "$fec" in rs544|none) ;; *) echo "Invalid FEC mode." >&2; exit 1 ;; esac
        case "$pause" in off|global|[0-7]) ;; *) echo "Invalid pause mode." >&2; exit 1 ;; esac
        directory="$output/${fec}_pause_${pause}"
        mkdir -- "$directory"
        options=(--fec "$fec" --pause "$pause")
        if [[ -n "$dry_run" ]]; then options+=(--dry-run); fi
        if ! traffic link --check-link; then
            printf 'The requested link configuration failed, traffic cases were not run.\n' > "$directory/blocked.txt"
            if [[ -z "$dry_run" ]]; then
                for port in 0 1 2 3; do
                    "$control" "$device" "$port" diagnose >> "$directory/link-diagnostics.log" 2>&1 || :
                done
            fi
            continue
        fi
        for group in "${selected[@]}"; do
            case "$group" in
                basic)
                    run basic bash "$root/integrations/tapasco/run_benchmark.sh" "$device" "$directory/basic" \
                        unicast,bidir,sizes,oversize,depth,gaps,latency,messages,message_throughput "${options[@]}" || :
                    ;;
                extended)
                    run extended bash "$root/integrations/tapasco/run_extended_benchmark.sh" "$device" "$directory/extended" \
                        boundaries,pairs,filters,recovery "${options[@]}" || :
                    ;;
                flow)
                    expectation=--expect-pause
                    if [[ "$pause" == off ]]; then expectation=--expect-loss; fi
                    for interval in 2 4 8 16 64; do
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
                    enabled_pause=$pause
                    if [[ "$enabled_pause" == off ]]; then enabled_pause=3; fi
                    traffic tx_pause_only --pause "$enabled_pause" --rx-pause off --sizes 1500 --packets 100000 \
                        --rx-interval 4 --expect-loss || :
                    traffic rx_pause_only --pause "$enabled_pause" --tx-pause off --sizes 1500 --packets 100000 \
                        --rx-interval 4 --expect-loss || :
                    traffic rx_limit --sizes 512 --rx-max-frame 516 || :
                    traffic rx_oversize --sizes 513 --rx-max-frame 516 --expect-rx-oversize || :
                    ;;
                maximum)
                    traffic maximum_frames --max-frame 9596 --sizes 9216,9217,9471,9472,9473,9595,9596 --packets 100000 || :
                    traffic beyond_maximum --max-frame 9596 --sizes 9597,9600 --packets 1000 --expect-oversize || :
                    traffic maximum_latency --max-frame 9596 --sizes 9596 --mode latency --packets 1000 || :
                    traffic maximum_messages --max-frame 9596 --sizes 9596 --mode latency --messages 64,1024,65536,1048576 --packets 100 || :
                    traffic maximum_throughput --max-frame 9596 --sizes 9596 --messages 1048576 --packets 128 || :
                    ;;
                soak)
                    traffic soak --sizes 1500 --packets 100000000 --soak-seconds "${SOAK_SECONDS:-1800}" || :
                    ;;
                continuous)
                    traffic continuous_jumbo --sizes 9000 --packets "${CONTINUOUS_PACKETS:-4000000000}" \
                        --timeout-ms "${CONTINUOUS_TIMEOUT_MS:-1800000}" || :
                    ;;
            esac
        done
    done
done
