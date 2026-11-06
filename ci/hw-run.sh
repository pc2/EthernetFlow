set -euo pipefail
host="$PWD/host-build/host_ethernet_flow_test"
xclbin="$PWD/ethernet_flow_test_hw.xclbin"
mkdir -p tmp
export TMPDIR="$PWD/tmp" TMP="$PWD/tmp" TEMP="$PWD/tmp"
# The MPI session directory holds the shared memory backing files of every rank and must not live on Lustre, /tmp is memory backed on the FPGA nodes.
export PRTE_MCA_prte_tmpdir_base=/tmp OMPI_MCA_orte_tmpdir_base=/tmp
mpi=(mpirun --map-by slot --rank-by slot --tag-output -n "$RUN_RANKS")

links=switch
timeout_ms=120000
wall=25m
host_args=()
# The flow control cases read one beat in four cycles, which keeps the receiver well below the line rate.
pfc_priority="${PFC_PRIORITY:-3}"
slow_receiver=(--rx-interval 4)
case "$TEST" in
  check_link) mode=unicast; host_args+=(--check-link) ;;
  check_direct) mode=unicast; links=direct; host_args+=(--check-link) ;;
  unicast|sizes|depth) mode=unicast ;;
  direct) mode=unicast; links=direct ;;
  bidir) mode=bidir ;;
  soak) mode=bidir; timeout_ms=1800000; wall=55m ;;
  incast) mode=incast ;;
  multicast) mode=multicast ;;
  pause) mode=unicast; links=direct; host_args+=(--pause global "${slow_receiver[@]}" --expect-pause both) ;;
  pfc) mode=unicast; links=direct; host_args+=(--pause "$pfc_priority" "${slow_receiver[@]}" --expect-pause both) ;;
  nopause) mode=unicast; links=direct; host_args+=(--pause off "${slow_receiver[@]}") ;;
  pfc_switch) mode=unicast; host_args+=(--pause "$pfc_priority" "${slow_receiver[@]}" --expect-pause receivers) ;;
  pfc_incast) mode=incast; host_args+=(--pause "$pfc_priority" --expect-pause senders) ;;
  *) echo "unknown TEST: $TEST" >&2; exit 1 ;;
esac
if [[ "${STRICT:-0}" == 1 ]]; then host_args+=(--strict); fi
if [[ -n "${RS_FEC:-}" ]]; then host_args+=(--rs-fec "$RS_FEC"); fi

# A card that does not come back from the reset keeps xbutil retrying, so the reset step is bounded.
timeout --signal=TERM --kill-after=30s 5m "${mpi[@]}" bash "$CI_PROJECT_DIR/test/scripts/rank.sh" reset 2>&1 | tee reset.log
bash "$CI_PROJECT_DIR/test/scripts/configure_links.sh" "$links" "$RUN_RANKS" 2>&1 | tee links.log
timeout --signal=TERM --kill-after=30s "$wall" "${mpi[@]}" bash "$CI_PROJECT_DIR/test/scripts/rank.sh" host "$host" \
  -p "$xclbin" --mode "$mode" --sizes "${SIZES//+/,}" --packets "${PKTS//+/,}" --iterations "$ITERATIONS" \
  --label "$TEST" --timeout-ms "$timeout_ms" --csv results.csv --link-csv link.csv \
  "${host_args[@]}" 2>&1 | tee host.log
