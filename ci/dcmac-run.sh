set -euo pipefail
if [[ -z ${SLURM_JOB_ID:-} || $(hostname -s) != "$FPGA_NODE" ]]; then
    echo "This test needs the allocated FPGA node $FPGA_NODE." >&2
    exit 1
fi
export ETHERNETFLOW_BENCH="$PWD/host/bin/ethernetflow-bench"
export ETHERNETFLOW_CTL="$PWD/host/bin/ethernetflow-ctl"
(cd image && sha256sum --check image.sha256)
tapasco-load-bitstream "$PWD/image/ethernetflow.pdi" 2>&1 | tee load.log
for port in 0 2; do
    "$ETHERNETFLOW_CTL" 0 "$port" diagnose > "image-diagnostic-$port.log"
    awk -F '|' '$2 ~ /^ *axis_taf_bp_thresh *$/ {gsub(/ /, "", $3); if ($3 == "0x00000000") found=1} END {exit !found}' "image-diagnostic-$port.log"
done
timestamp=$(jq -er .Timestamp image/image-status.json)
awk -F '|' -v expected="$timestamp" '$2 ~ /^ *Image timestamp *$/ {gsub(/ /, "", $3); if ($3 == expected) found=1} END {exit !found}' image-diagnostic-0.log
grep -q "software: \"Vivado\", year: ${TOOLCHAIN%.*}, release: ${TOOLCHAIN#*.}," image-diagnostic-0.log
export SWEEP_FECS=rs544 SWEEP_PAUSES="$PAUSE" SWEEP_GROUPS="$PROFILE"
export CONTINUOUS_PACKETS=4294967295 CONTINUOUS_TIMEOUT_MS=2700000
timeout --signal=TERM --kill-after=30s 80m \
    bash "$CI_PROJECT_DIR/benchmarks/host/tapasco/run_sweep.sh" 0 "$PWD/results" 2>&1 | tee benchmark.log
