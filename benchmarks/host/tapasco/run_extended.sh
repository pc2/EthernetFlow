#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
device=${1:?Specify the TLKM device identifier.}
output=${2:?Specify a new result directory.}
tests=${3:-boundaries,pfc_priorities,backpressure,late_receiver,pairs,filters,recovery,continuous}
shift "$(( $# < 3 ? $# : 3 ))"
options=("$@")
dry_run=
for option in "${options[@]}"; do
    if [[ "$option" == --dry-run ]]; then dry_run=--dry-run; fi
done
runner=${ETHERNETFLOW_BENCH:-"$root/build/tapasco-control/debug/ethernetflow-bench"}
control=${ETHERNETFLOW_CTL:-"$root/build/tapasco-control/debug/ethernetflow-ctl"}
if [[ ! -x "$runner" || ! -x "$control" ]]; then
    echo "Build the Rust host programs before running the benchmark." >&2
    exit 1
fi
if [[ -e "$output" ]]; then
    echo "The result directory already exists: $output" >&2
    exit 1
fi
mkdir -p -- "$output"
output=$(cd -- "$output" && pwd)
printf 'Result directory: %s\n' "$output"
printf 'test,exit_status,elapsed_seconds\n' > "$output/suite_status.csv"
suite_failed=0

snapshot() {
    local phase=$1 port result=0
    for port in 0 1 2 3; do
        printf '| Phase | Physical port |\n| %s | %s |\n' "$phase" "$port"
        "$control" "$device" "$port" diagnose || result=$?
    done
    return "$result"
}

finish() {
    local result=$? diagnostic_status=0
    trap - EXIT
    if (( result == 0 && suite_failed != 0 )); then result=1; fi
    if [[ -z "$dry_run" ]]; then
        snapshot after_tests > "$output/after.log" 2>&1 || diagnostic_status=$?
        if ((result == 0 && diagnostic_status != 0)); then
            result=$diagnostic_status
        fi
    fi
    printf 'tests=%s\ndry_run=%s\nexit_status=%s\n' "$tests" "${dry_run:-false}" "$result" > "$output/result.txt"
    printf 'Result directory: %s\nExtended test exit status: %s\n' "$output" "$result"
    exit "$result"
}
trap finish EXIT

run_case() {
    local name=$1 started=$SECONDS result=0
    shift
    local args=("$device" --ports 0,1,2,3 --csv "$output/$name.csv" "${options[@]}" "$@")
    printf 'Running %s on device %s.\n' "$name" "$device"
    printf '%q ' "$runner" "${args[@]}" > "$output/$name.command"
    printf '\n' >> "$output/$name.command"
    "$runner" "${args[@]}" 2>&1 | tee "$output/$name.log" || result=$?
    printf '%s,%s,%s\n' "$name" "$result" "$((SECONDS - started))" >> "$output/suite_status.csv"
    if (( result != 0 )); then
        suite_failed=1
        if (( result == 3 || result == 101 || result >= 128 )); then exit "$result"; fi
        if [[ "$name" == initialize ]]; then return "$result"; fi
        if [[ ${ETHERNETFLOW_KEEP_GOING:-0} == 1 ]]; then return 0; fi
    fi
    return "$result"
}

traffic() {
    local name=$1
    shift
    run_case "$name" --reuse-links "$@"
}

if [[ -z "$dry_run" ]]; then
    snapshot before_tests > "$output/before.log" 2>&1
fi
run_case initialize --check-link
traffic baseline --sizes 64,1500,9000 --packets 10000
IFS=, read -r -a selected <<< "$tests"
for test in "${selected[@]}"; do
    case "$test" in
        boundaries)
            traffic boundaries --sizes 511,512,513,1023,1024,1025,1518,1522,2047,2048,2049,4095,4096,4097,8191,8192,8193,9215,9216 --packets 10000
            ;;
        pfc_priorities)
            for priority in 0 1 2 3 4 5 6 7; do
                traffic "pfc_$priority" --sizes 64,129,1500,9000 --packets 100000 --pause "$priority" --rx-interval 4 --expect-pause
            done
            ;;
        backpressure)
            for interval in 2 8 16 64; do
                traffic "backpressure_$interval" --sizes 1500,9000 --packets 100000 --rx-interval "$interval" --expect-pause
            done
            ;;
        late_receiver)
            for delay in 10000 30000; do
                traffic "late_receiver_$delay" --sizes 1500 --packets 100000 --rx-delay-ms "$delay" --timeout-ms 60000 --expect-pause
            done
            ;;
        pairs)
            for ports in 0,2 1,3 0,1,2,3; do
                traffic "ports_${ports//,/_}" --ports "$ports" --sizes 64,129,1500,9000 --packets 100000
            done
            ;;
        filters)
            for filter in broadcast broadcast_drop wrong_unicast promiscuous multicast_missing multicast_all; do
                traffic "filter_$filter" --filter-case "$filter" --sizes 64,129,1500,9000 --packets 10000
            done
            for entry in 0 15 31; do
                for filter in multicast_joined multicast_removed; do
                    traffic "filter_${filter}_$entry" --filter-case "$filter" --group-index "$entry" --sizes 64,129,1500,9000 --packets 10000
                done
            done
            traffic filter_unicast_restored --sizes 64,1500,9000 --packets 10000
            ;;
        recovery)
            for port in 0 1 2 3; do
                traffic "recovery_$port" --recover-port "$port" --sizes 1500 --packets 100000 --iterations 3
            done
            ;;
        continuous)
            traffic continuous_jumbo --max-frame 9596 --sizes 9596 --packets 4294967295 --timeout-ms 2700000
            ;;
        *) echo "Unknown extended cable test: $test" >&2; exit 1 ;;
    esac
done
