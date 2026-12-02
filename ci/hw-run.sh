set -euo pipefail
host="$PWD/host-build/host_ethernet_flow_test"
xclbin="$PWD/ethernet_flow_test_hw.xclbin"
mpi=(mpirun --map-by slot --rank-by slot --tag-output -n "$RUN_RANKS")

# PORTS lists the ports of every card separated by plus signs, the pair topology and the latency cases through the switch set both ports themselves.
port_list="${PORTS:-0}"
timeout_ms=120000
wall=25m
host_args=()
cross_ports=0
# The flow control cases read one beat in four cycles, which keeps the receiver well below the line rate.
pfc_priority="${PFC_PRIORITY:-3}"
slow_receiver=(--rx-interval 4)
late_receiver_ms=2000
# The Ethernet switch ports run with RS(528,514), both ends of a link must agree.
fec="${FEC:-rs528}"
links="${TOPOLOGY:?TOPOLOGY required, switch, direct, pair or loopback}"
switch_layout="${SWITCH_LAYOUT:-per_port}"
case "$switch_layout" in
  shared|per_port) ;;
  *) echo "unknown SWITCH_LAYOUT: $switch_layout" >&2; exit 1 ;;
esac
if [[ "$TOPOLOGY" == switch && "$switch_layout" == per_port ]]; then
  case "$TEST" in
    latency|messages) echo "$TEST requires a shared VLAN between both ports" >&2; exit 1 ;;
  esac
  host_args+=(--multicast-per-port)
fi
case "$TOPOLOGY" in
  switch|direct) ;;
  # Port 0 and port 1 of every card are connected to each other, so frames from port p arrive at port 1 - p.
  pair) port_list=0+1; cross_ports=1 ;;
  # Every port loops back inside its transceiver and sends nothing to its link partner, so the switch links stay.
  loopback) links=switch; host_args+=(--pma-loopback) ;;
  *) echo "unknown TOPOLOGY: $TOPOLOGY" >&2; exit 1 ;;
esac
# A slow receiver must send pause frames, without the switch in between its sender must also be paused.
slow_expect=both
if [[ "$TOPOLOGY" == switch ]]; then slow_expect=receivers; fi
case "$TEST" in
  check_link) mode=unicast; host_args+=(--check-link) ;;
  vlan_isolation)
    if [[ "$TOPOLOGY" != switch || "$switch_layout" != per_port || ( "$port_list" != 0+1 && "$port_list" != 1+0 ) || "$RUN_RANKS" -lt 2 || "${STRICT:-0}" != 1 ]]; then
      echo "vlan_isolation requires switch, SWITCH_LAYOUT=per_port, PORTS=0+1, at least two ranks and STRICT=1" >&2
      exit 1
    fi
    mode=unicast; host_args+=(--check-vlan-isolation) ;;
  unicast|sizes|depth) mode=unicast ;;
  bidir|message_throughput) mode=bidir ;;
  # A pause of 64 kernel cycles after every 16 frames lets the TX FIFO run empty.
  gaps) mode=bidir; host_args+=(--gap-frames 16 --gap-cycles 64) ;;
  soak)
    mode=bidir; timeout_ms=5400000; wall=100m
    # Without FEC a link damages a few frames in a billion, the soak passes them when the MAC flagged them.
    if [[ "$fec" == none ]]; then host_args+=(--tolerate-link-errors); fi ;;
  incast) mode=incast ;;
  multicast) mode=multicast ;;
  filter) mode=multicast; host_args+=(--group-members "$(( (RUN_RANKS - 1) / 2 ))") ;;
  pause) mode=unicast; host_args+=(--pause global "${slow_receiver[@]}" --expect-pause "$slow_expect") ;;
  pfc) mode=unicast; host_args+=(--pause "$pfc_priority" "${slow_receiver[@]}" --expect-pause "$slow_expect") ;;
  nopause) mode=unicast; host_args+=(--pause off "${slow_receiver[@]}") ;;
  # One frame or message at a time to the own card, the receive kernel acknowledges the last frame to the sender.
  # Through the switch a frame goes from port p to port 1 - p of the own card, a looped port gets its own frames back.
  latency|messages)
    mode=latency
    if [[ "$TOPOLOGY" == switch ]]; then port_list=0+1; cross_ports=1; fi ;;
  pfc_incast) mode=incast; host_args+=(--pause "$pfc_priority" --expect-pause senders) ;;
  # The receivers start seconds after the senders, so the switch or the own port must hold the senders until the receivers read.
  late_receiver) mode=unicast; host_args+=(--pause "$pfc_priority" --rx-delay-ms "$late_receiver_ms" --expect-pause both) ;;
  *) echo "unknown TEST: $TEST" >&2; exit 1 ;;
esac
if [[ "$cross_ports" == 1 ]]; then host_args+=(--cross-ports); fi
host_args+=(--ports "${port_list//+/,}")
if [[ -n "${MESSAGES:-}" ]]; then host_args+=(--messages "${MESSAGES//+/,}"); fi
ports=1
if [[ "$port_list" == *1* ]]; then ports=2; fi
if [[ "${STRICT:-0}" == 1 ]]; then host_args+=(--strict); fi
host_args+=(--fec "$fec")
if [[ -n ${MAX_FRAME:-} ]]; then host_args+=(--max-frame "$MAX_FRAME"); fi
if [[ -n ${PAUSE:-} ]]; then host_args+=(--pause "$PAUSE"); fi

# A card that does not come back from the reset keeps xbutil retrying, so the reset step is bounded.
timeout --signal=TERM --kill-after=30s 5m "${mpi[@]}" bash "$CI_PROJECT_DIR/benchmarks/host/xrt/scripts/rank.sh" reset 2>&1 | tee reset.log
bash "$CI_PROJECT_DIR/benchmarks/host/xrt/scripts/configure_links.sh" "$links" "$RUN_RANKS" "$ports" 2>&1 | tee links.log
status=0
timeout --signal=TERM --kill-after=30s "$wall" "${mpi[@]}" bash "$CI_PROJECT_DIR/benchmarks/host/xrt/scripts/rank.sh" host "$host" \
  -p "$xclbin" --mode "$mode" --sizes "${SIZES//+/,}" --packets "${PKTS//+/,}" --iterations "$ITERATIONS" \
  --label "$TEST" --timeout-ms "$timeout_ms" --csv results.csv --link-csv link.csv \
  "${host_args[@]}" 2>&1 | tee host.log || status=$?
# The management side of a card can time out the first image download after the node was idle, a new job resets the cards and loads the image again.
# Exit 75 asks the CI component for that new job.
if (( status != 0 )) && grep -q "Can't reach out to mgmt for xclbin downloading" host.log; then
  exit 75
fi
exit "$status"
