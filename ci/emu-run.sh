set -euo pipefail
cmake -S "$CI_PROJECT_DIR/test" -B host-build -DBUILD_TARGET="$TARGET" -DFPGA_PLATFORM="$ETHERNET_FLOW_PLATFORM"
cmake --build host-build --parallel 4 --target host
mkdir -p run tmp
export TMPDIR="$PWD/tmp" TMP="$PWD/tmp" TEMP="$PWD/tmp"
export PRTE_MCA_prte_tmpdir_base="$TMPDIR" OMPI_MCA_orte_tmpdir_base="$TMPDIR"
cp "ethernet_flow_test_$TARGET.xclbin" emconfig.json ethernet_switch host-build/host_ethernet_flow_test run/
chmod +x run/ethernet_switch
# Emulated cycles are loop iterations in sw_emu and simulated cycles in hw_emu, so the idle times stay short.
idle_timeout_ms=200
drain_idle_ms=50
wall=50m
if [[ "$TARGET" == hw_emu ]]; then idle_timeout_ms=1; drain_idle_ms=1; wall=40m; fi
flow_args=()
if [[ -n "${PAUSE:-}" ]]; then flow_args+=(--pause "$PAUSE"); fi
if [[ -n "${RX_INTERVAL:-}" ]]; then flow_args+=(--rx-interval "$RX_INTERVAL"); fi
if [[ -n "${EXPECT_PAUSE:-}" ]]; then flow_args+=(--expect-pause "$EXPECT_PAUSE"); fi
BUILD_DIR="$PWD/run" timeout --signal=TERM --kill-after=1m "$wall" \
  bash "$CI_PROJECT_DIR/test/scripts/run_emu.sh" "$TARGET" "$TOPOLOGY" "$RUN_RANKS" \
  --mode "$MODE" --sizes "${SIZES//+/,}" --packets "${PKTS//+/,}" --iterations "$ITERATIONS" \
  --label "emu-$TOPOLOGY-$MODE${PAUSE:+-pause-$PAUSE}" --idle-timeout-ms "$idle_timeout_ms" --drain-idle-ms "$drain_idle_ms" \
  --timeout-ms 3600000 "${flow_args[@]}" \
  --csv "$PWD/results.csv" --link-csv "$PWD/link.csv" --strict 2>&1 | tee emu-host.log
