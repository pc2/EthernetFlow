set -euo pipefail
cmake -S "$CI_PROJECT_DIR/test" -B host-build -DBUILD_TARGET="$TARGET" -DFPGA_PLATFORM="$ETHERNET_FLOW_PLATFORM"
cmake --build host-build --parallel 4 --target host
mkdir -p run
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
if [[ -n "${GROUP_MEMBERS:-}" ]]; then flow_args+=(--group-members "$GROUP_MEMBERS"); fi
if [[ -n "${MESSAGES:-}" ]]; then flow_args+=(--messages "${MESSAGES//+/,}"); fi
# Every listed port needs its link in the topology, pair always connects port 0 with port 1.
links_per_fpga=1
if [[ -n "${PORTS:-}" ]]; then
  flow_args+=(--ports "${PORTS//+/,}")
  [[ "$PORTS" == *1* ]] && links_per_fpga=2
fi
if [[ "${CROSS_PORTS:-0}" == 1 ]]; then flow_args+=(--cross-ports); fi
LINKS_PER_FPGA="$links_per_fpga" BUILD_DIR="$PWD/run" timeout --signal=TERM --kill-after=1m "$wall" \
  bash "$CI_PROJECT_DIR/test/scripts/run_emu.sh" "$TARGET" "$TOPOLOGY" "$RUN_RANKS" \
  --mode "$MODE" --sizes "${SIZES//+/,}" --packets "${PKTS//+/,}" --iterations "$ITERATIONS" \
  --label "emu-$TOPOLOGY-$MODE${PAUSE:+-pause-$PAUSE}${GROUP_MEMBERS:+-members-$GROUP_MEMBERS}${PORTS:+-ports-$PORTS}" --idle-timeout-ms "$idle_timeout_ms" --drain-idle-ms "$drain_idle_ms" \
  --timeout-ms 3600000 "${flow_args[@]}" \
  --csv "$PWD/results.csv" --link-csv "$PWD/link.csv" --strict 2>&1 | tee emu-host.log
