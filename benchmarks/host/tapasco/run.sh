#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
device=${1:?Specify the TLKM device identifier.}
output=${2:?Specify a new result directory.}
tests=${3:-check_link,unicast,bidir,sizes,oversize,depth,gaps,pfc,late_receiver,latency,messages,message_throughput}
shift "$(( $# < 3 ? $# : 3 ))"
options=()
reuse=()
performance_sizes=64,128,129,256,512,1024,1500,4096,9000
message_sizes=64,128,256,512,1024,2048,4096,8192,16384,32768,65536,131072,262144,524288,1048576
base_limit=9216
previous=
for option in "$@"; do
    if [[ "$previous" == --max-frame ]]; then base_limit=$option; fi
    previous=$option
    if [[ "$option" == --reuse-links ]]; then reuse=(--reuse-links); else options+=("$option"); fi
done
current_limit=$base_limit
initialized=${#reuse[@]}
runner=${ETHERNETFLOW_BENCH:-"$root/build/tapasco-control/debug/ethernetflow-bench"}
if [[ ! -x "$runner" ]]; then
    echo "Build the Rust host programs before running the benchmark." >&2
    exit 1
fi
if [[ -e "$output" ]]; then
    echo "The result directory already exists: $output" >&2
    exit 1
fi
mkdir -p -- "$output"
output=$(cd -- "$output" && pwd)
printf 'test,exit_status,elapsed_seconds\n' > "$output/suite_status.csv"
suite_failed=0
finish() {
    local result=$?
    trap - EXIT
    if (( result == 0 && suite_failed != 0 )); then result=1; fi
    printf 'tests=%s\nexit_status=%s\n' "$tests" "$result" > "$output/result.txt"
    exit "$result"
}
trap finish EXIT
run_case() {
    local name=$1 started=$SECONDS result=0
    shift
    printf 'Running %s on device %s.\n' "$name" "$device"
    local args=("$device" --ports 0,1,2,3 --csv "$output/$name.csv" "${options[@]}" "${reuse[@]}" "$@")
    printf '%q ' "$runner" "${args[@]}" > "$output/$name.command"
    printf '\n' >> "$output/$name.command"
    "$runner" "${args[@]}" 2>&1 | tee "$output/$name.log" || result=$?
    printf '%s,%s,%s\n' "$name" "$result" "$((SECONDS - started))" >> "$output/suite_status.csv"
    if (( result != 0 )); then
        suite_failed=1
        if (( result == 3 || result == 101 || result >= 128 )); then exit "$result"; fi
        if [[ "$name" == initialize_* || "$name" == check_link ]]; then return "$result"; fi
        if [[ ${ETHERNETFLOW_KEEP_GOING:-0} == 1 ]]; then return 0; fi
    fi
    return "$result"
}
IFS=, read -r -a selected <<< "$tests"
for test in "${selected[@]}"; do
    args=(--sizes 64,1500,9000 --packets 10000)
    case "$test" in
        check_link) args=(--check-link) ;;
        unicast) args+=(--mode unicast) ;;
        bidir) args+=(--mode bidir) ;;
        sizes) args=(--sizes 32,33,59,60,63,64,65,127,128,129,255,256,257,1500,9000,9216 --packets 1000) ;;
        oversize) args=(--sizes 9217,9600 --packets 1000 --expect-oversize) ;;
        depth) args=(--sizes 1500 --packets 1,10,100,1000,10000,100000,1000000) ;;
        gaps) args+=(--gap-frames 16 --gap-cycles 1024) ;;
        pause) args=(--sizes 1500,9000 --packets 100000 --pause global --rx-interval 4 --expect-pause) ;;
        pfc) args=(--sizes 1500,9000 --packets 100000 --pause 3 --rx-interval 4 --expect-pause) ;;
        nopause) args=(--sizes 1500,9000 --packets 100000 --pause off --rx-interval 4 --expect-loss) ;;
        late_receiver) args=(--sizes 1500 --packets 100000 --rx-delay-ms 2000 --expect-pause) ;;
        latency) args=(--mode latency --sizes "$performance_sizes" --packets 1000) ;;
        messages) args=(--mode latency --sizes "$performance_sizes" --messages "$message_sizes" --packets 100) ;;
        message_throughput) args=() ;;
        soak) args=(--max-frame 9596 --sizes 9596 --packets 100000000 --soak-seconds "${SOAK_SECONDS:-1800}") ;;
        *) echo "Unknown direct cable test: $test" >&2; exit 1 ;;
    esac
    limit=$base_limit
    if [[ "$test" == soak ]]; then limit=9596; fi
    if (( initialized == 0 )) || [[ "$limit" != "$current_limit" ]]; then
        if [[ "$limit" != "$current_limit" ]]; then reuse=(); fi
        name="initialize_$test"
        if [[ "$test" == check_link ]]; then name=$test; fi
        run_case "$name" --check-link --max-frame "$limit"
        current_limit=$limit
        initialized=1
        reuse=(--reuse-links)
        if [[ "$test" == check_link ]]; then continue; fi
    fi
    if [[ "$test" == message_throughput ]]; then
        for bytes in ${message_sizes//,/ }; do
            run_case "message_throughput_$bytes" --mode bidir --sizes "$performance_sizes" \
                --messages "$bytes" --packets "$((134217728 / bytes))"
        done
        continue
    fi
    run_case "$test" "${args[@]}"
done
