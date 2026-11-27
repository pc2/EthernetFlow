#!/usr/bin/env bash
# configure_links.sh <switch|direct|pair> <ranks> [ports]
# Connects the first ports of every rank to the Ethernet switch, pairs the ranks port by port directly through the
# optical switch, or connects port 0 with port 1 of every rank, ports defaults to one.
# FIXED_LINKS=1 marks nodes whose ports are cabled to the Ethernet switch without the optical switch.
set -euo pipefail

mode="${1:?mode required: switch|direct|pair}"
ranks="${2:?rank count required}"
ports="${3:-1}"
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
topomux="$script_dir/../../../../tools/topomux"

case "$mode" in
  switch|direct) ;;
  pair) ports=2 ;;
  *) echo "unknown mode: $mode" >&2; exit 1 ;;
esac

if [[ "${FIXED_LINKS:-0}" == 1 ]]; then
  if [[ "$mode" != switch ]]; then
    echo "fixed links reach only the Ethernet switch, $mode links are not possible" >&2
    exit 1
  fi
  echo "$mode links: fixed cabling"
  exit 0
fi

# Ranks fill the three FPGAs of a node before the next node, like the Slurm allocation.
links=$("$topomux" "$mode" "$ranks" --backend hardware --platform n2u280 --links-per-fpga "$ports")
echo "$mode links: $links"
changeFPGAlinksXilinx $links
