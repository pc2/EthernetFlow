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
BASH
chmod u+x "$output/runner"
export ETHERNETFLOW_BENCH="$output/runner" ETHERNETFLOW_CTL="$output/runner"
export SWEEP_FECS=rs544 SWEEP_PAUSES=3 SWEEP_GROUPS=maximum
export FAIL_CASE=maximum_frames

status=0
FAIL_CODE=2 bash "$root/benchmarks/host/tapasco/run_sweep.sh" 0 "$output/measurement_failure" --dry-run > "$output/measurement_failure.log" 2>&1 || status=$?
[[ "$status" == 1 ]]
rg -q '^rs544,3,maximum_throughput,0,' "$output/measurement_failure/sweep_status.csv"

status=0
FAIL_CODE=3 bash "$root/benchmarks/host/tapasco/run_sweep.sh" 0 "$output/active_kernel" --dry-run > "$output/active_kernel.log" 2>&1 || status=$?
[[ "$status" == 3 ]]
[[ -f "$output/active_kernel/reload_required.txt" ]]
if rg -q 'beyond_maximum' "$output/active_kernel/sweep_status.csv"; then exit 1; fi

status=0
FAIL_CASE=link FAIL_CODE=1 bash "$root/benchmarks/host/tapasco/run_sweep.sh" 0 "$output/link_failure" --dry-run > "$output/link_failure.log" 2>&1 || status=$?
[[ "$status" == 1 ]]
[[ -f "$output/link_failure/rs544_pause_3/blocked.txt" ]]
if rg -q 'maximum_frames' "$output/link_failure/sweep_status.csv"; then exit 1; fi

status=0
export SWEEP_GROUPS=basic FAIL_CASE=unicast
FAIL_CODE=2 bash "$root/benchmarks/host/tapasco/run_sweep.sh" 0 "$output/basic_failure" --dry-run > "$output/basic_failure.log" 2>&1 || status=$?
[[ "$status" == 1 ]]
rg -q '^message_throughput_1048576,0,' "$output/basic_failure/rs544_pause_3/basic/suite_status.csv"

status=0
FAIL_CODE=3 bash "$root/benchmarks/host/tapasco/run_sweep.sh" 0 "$output/basic_active_kernel" --dry-run > "$output/basic_active_kernel.log" 2>&1 || status=$?
[[ "$status" == 3 ]]
[[ -f "$output/basic_active_kernel/reload_required.txt" ]]
if rg -q '^bidir,' "$output/basic_active_kernel/rs544_pause_3/basic/suite_status.csv"; then exit 1; fi
printf 'PASS: sweep failures preserve results and stop before reusing active kernels.\n'
