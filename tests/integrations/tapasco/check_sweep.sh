#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
output=${1:?Specify a new result directory.}
if [[ -e "$output" ]]; then
    echo "The result directory must be new." >&2
    exit 1
fi
mkdir -p -- "$output"
output=$(cd -- "$output" && pwd)
cat > "$output/runner" <<'BASH'
#!/usr/bin/env bash
set -euo pipefail
dry_run=0
for argument in "$@"; do
    if [[ "$argument" == --dry-run ]]; then dry_run=1; fi
done
if (( dry_run == 0 )); then exit 99; fi
for argument in "$@"; do
    if [[ "$argument" == *"${FAIL_CASE}.csv" ]]; then exit "$FAIL_CODE"; fi
done
if [[ -n ${LINK_STATE:-} ]]; then
    fec=rs544 address=02:00:00:00:00:01 quanta=65535 refresh=32767 maximum=9216 receive_maximum=9600 reuse=0
    while (( $# > 0 )); do
        case "$1" in
            --fec) fec=$2; shift ;;
            --address) address=$2; shift ;;
            --pause-quanta) quanta=$2; shift ;;
            --pause-refresh) refresh=$2; shift ;;
            --max-frame) maximum=$2; shift ;;
            --rx-max-frame) receive_maximum=$2; shift ;;
            --reuse-links) reuse=1 ;;
        esac
        shift
    done
    signature="$fec $address $quanta $refresh $maximum $receive_maximum"
    if (( reuse )); then
        [[ -f "$LINK_STATE" && $(cat "$LINK_STATE") == "$signature" ]] || exit 98
    else
        printf '%s\n' "$signature" > "$LINK_STATE"
        printf '%s\n' "$signature" >> "$LINK_STATE.initializations"
    fi
fi
BASH
chmod u+x "$output/runner"
export ETHERNETFLOW_BENCH="$output/runner" ETHERNETFLOW_CTL="$output/runner"
export SWEEP_FECS=rs544 SWEEP_PAUSES=3 SWEEP_GROUPS=maximum
export FAIL_CASE=maximum_frames

status=0
FAIL_CODE=2 bash "$root/benchmarks/host/tapasco/run_sweep.sh" 0 "$output/measurement_failure" --dry-run > "$output/measurement_failure.log" 2>&1 || status=$?
[[ "$status" == 1 ]]
grep -q '^rs544,3,maximum_throughput_1048576,0,' "$output/measurement_failure/sweep_status.csv"

status=0
FAIL_CODE=3 bash "$root/benchmarks/host/tapasco/run_sweep.sh" 0 "$output/active_kernel" --dry-run > "$output/active_kernel.log" 2>&1 || status=$?
[[ "$status" == 3 ]]
[[ -f "$output/active_kernel/reload_required.txt" ]]
if grep -q 'beyond_maximum' "$output/active_kernel/sweep_status.csv"; then exit 1; fi

status=0
FAIL_CASE=link FAIL_CODE=1 bash "$root/benchmarks/host/tapasco/run_sweep.sh" 0 "$output/link_failure" --dry-run > "$output/link_failure.log" 2>&1 || status=$?
[[ "$status" == 1 ]]
[[ -f "$output/link_failure/rs544_pause_3/blocked.txt" ]]
if grep -q 'maximum_frames' "$output/link_failure/sweep_status.csv"; then exit 1; fi

status=0
export SWEEP_GROUPS=basic FAIL_CASE=unicast
FAIL_CODE=2 bash "$root/benchmarks/host/tapasco/run_sweep.sh" 0 "$output/basic_failure" --dry-run > "$output/basic_failure.log" 2>&1 || status=$?
[[ "$status" == 1 ]]
grep -q '^message_throughput_1048576,0,' "$output/basic_failure/rs544_pause_3/basic/suite_status.csv"

status=0
FAIL_CODE=3 bash "$root/benchmarks/host/tapasco/run_sweep.sh" 0 "$output/basic_active_kernel" --dry-run > "$output/basic_active_kernel.log" 2>&1 || status=$?
[[ "$status" == 3 ]]
[[ -f "$output/basic_active_kernel/reload_required.txt" ]]
if grep -q '^bidir,' "$output/basic_active_kernel/rs544_pause_3/basic/suite_status.csv"; then exit 1; fi
printf 'PASS: sweep failures preserve results and stop before reusing active kernels.\n'

for profile in functional performance continuous; do
    export LINK_STATE="$output/$profile.state"
    FAIL_CASE=never FAIL_CODE=2 SWEEP_GROUPS="$profile" \
        bash "$root/benchmarks/host/tapasco/run_sweep.sh" 0 "$output/$profile" --dry-run > "$output/$profile.log" 2>&1
    case "$profile" in functional) expected=6 ;; performance) expected=2 ;; continuous) expected=1 ;; esac
    [[ $(wc -l < "$LINK_STATE.initializations") == "$expected" ]]
done
export LINK_STATE="$output/direct.state"
FAIL_CASE=never FAIL_CODE=2 bash "$root/benchmarks/host/tapasco/run.sh" 0 "$output/direct" check_link,bidir,sizes,latency --dry-run > "$output/direct.log" 2>&1
[[ $(wc -l < "$LINK_STATE.initializations") == 1 ]]
printf 'PASS: compatible cases reuse links and native configuration changes initialize them.\n'
