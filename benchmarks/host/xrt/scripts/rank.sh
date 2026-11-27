#!/usr/bin/env bash
# Maps the local MPI rank to its FPGA, the PCI addresses match acl0 to acl2 of the optical switch.
set -euo pipefail

mode="${1:?mode required: host|reset}"
shift
local_rank="${OMPI_COMM_WORLD_LOCAL_RANK:?missing local MPI rank}"

case "$local_rank" in
  0) bdf=0000:a1:00.1 ;;
  1) bdf=0000:81:00.1 ;;
  2) bdf=0000:01:00.1 ;;
  *) echo "unsupported local FPGA rank: $local_rank" >&2; exit 1 ;;
esac
echo "local rank $local_rank uses device $bdf" >&2

case "$mode" in
  host) exec "$@" --device "$bdf" ;;
  reset) exec xbutil reset --force --device "$bdf" ;;
  *) echo "unknown mode: $mode" >&2; exit 1 ;;
esac
