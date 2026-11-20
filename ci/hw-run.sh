set -euo pipefail
host="$PWD/host-build/host_ethernet_flow_test"
xclbin="$PWD/ethernet_flow_test_hw.xclbin"
mpi=(mpirun --map-by slot --rank-by slot --tag-output -n "$RUN_RANKS")

links=switch
# PORTS lists the ports of every card separated by plus signs, the two port cases set both themselves.
port_list="${PORTS:-0}"
timeout_ms=120000
wall=25m
host_args=()
# The flow control cases read one beat in four cycles, which keeps the receiver well below the line rate.
pfc_priority="${PFC_PRIORITY:-3}"
slow_receiver=(--rx-interval 4)
late_receiver_ms=2000
# The Ethernet switch ports run with RS(528,514), both ends of a link must agree.
fec="${FEC:-rs528}"
case "$TEST" in
  check_link) mode=unicast; host_args+=(--check-link) ;;
  check_direct) mode=unicast; links=direct; host_args+=(--check-link) ;;
  check_pair) mode=unicast; links=pair; port_list=0+1; host_args+=(--check-link) ;;
  pair) mode=bidir; links=pair; port_list=0+1; host_args+=(--cross-ports) ;;
  dual) mode=bidir; port_list=0+1 ;;
  unicast|sizes|depth) mode=unicast ;;
  direct) mode=unicast; links=direct ;;
  bidir) mode=bidir ;;
  # A pause of 64 kernel cycles after every 16 frames lets the TX FIFO run empty.
  gaps) mode=bidir; host_args+=(--gap-frames 16 --gap-cycles 64) ;;
  soak)
    mode=bidir; timeout_ms=1800000; wall=55m
    # Without FEC a link damages a few frames in a billion, the soak passes them when the MAC flagged them.
    if [[ "$fec" == none ]]; then host_args+=(--tolerate-link-errors); fi ;;
  incast) mode=incast ;;
  multicast) mode=multicast ;;
  groups) mode=multicast; host_args+=(--group-members "$(( (RUN_RANKS - 1) / 2 ))") ;;
  pause) mode=unicast; links=direct; host_args+=(--pause global "${slow_receiver[@]}" --expect-pause both) ;;
  pfc) mode=unicast; links=direct; host_args+=(--pause "$pfc_priority" "${slow_receiver[@]}" --expect-pause both) ;;
  nopause) mode=unicast; links=direct; host_args+=(--pause off "${slow_receiver[@]}") ;;
  # Every port loops back inside its transceiver, so one card tests flow control without the switch.
  loop_pause) mode=unicast; host_args+=(--pma-loopback --pause global "${slow_receiver[@]}" --expect-pause both) ;;
  loop_pfc) mode=unicast; host_args+=(--pma-loopback --pause "$pfc_priority" "${slow_receiver[@]}" --expect-pause both) ;;
  loop_nopause) mode=unicast; host_args+=(--pma-loopback --pause off "${slow_receiver[@]}") ;;
  # One frame or message at a time from port p to port 1 - p of the own card, the receive kernel acknowledges the last frame to the sender.
  latency|messages) mode=latency; port_list=0+1; host_args+=(--cross-ports) ;;
  # The same with every port looped back inside its transceiver, so the difference to latency is the path through the switch.
  loop_latency|loop_messages) mode=latency; host_args+=(--pma-loopback) ;;
  pfc_switch) mode=unicast; host_args+=(--pause "$pfc_priority" "${slow_receiver[@]}" --expect-pause receivers) ;;
  pfc_incast) mode=incast; host_args+=(--pause "$pfc_priority" --expect-pause senders) ;;
  # The receivers start seconds after the senders, so the switch must hold the senders until the receivers read.
  late_receiver) mode=unicast; host_args+=(--pause "$pfc_priority" --rx-delay-ms "$late_receiver_ms" --expect-pause both) ;;
  # The same inside one card, every looped port pauses its own sender.
  loop_late_receiver) mode=unicast; host_args+=(--pma-loopback --pause "$pfc_priority" --rx-delay-ms "$late_receiver_ms" --expect-pause both) ;;
  *) echo "unknown TEST: $TEST" >&2; exit 1 ;;
esac
host_args+=(--ports "${port_list//+/,}")
if [[ -n "${MESSAGES:-}" ]]; then host_args+=(--messages "${MESSAGES//+/,}"); fi
ports=1
if [[ "$port_list" == *1* ]]; then ports=2; fi
if [[ "${STRICT:-0}" == 1 ]]; then host_args+=(--strict); fi
host_args+=(--fec "$fec")

# A card that does not come back from the reset keeps xbutil retrying, so the reset step is bounded.
timeout --signal=TERM --kill-after=30s 5m "${mpi[@]}" bash "$CI_PROJECT_DIR/test/scripts/rank.sh" reset 2>&1 | tee reset.log
bash "$CI_PROJECT_DIR/test/scripts/configure_links.sh" "$links" "$RUN_RANKS" "$ports" 2>&1 | tee links.log
timeout --signal=TERM --kill-after=30s "$wall" "${mpi[@]}" bash "$CI_PROJECT_DIR/test/scripts/rank.sh" host "$host" \
  -p "$xclbin" --mode "$mode" --sizes "${SIZES//+/,}" --packets "${PKTS//+/,}" --iterations "$ITERATIONS" \
  --label "$TEST" --timeout-ms "$timeout_ms" --csv results.csv --link-csv link.csv \
  "${host_args[@]}" 2>&1 | tee host.log
