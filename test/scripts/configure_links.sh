#!/usr/bin/env bash
# configure_links.sh <switch|direct> <ranks>
# Connects QSFP0 of every rank to the Ethernet switch or pairs the ranks directly through the optical switch.
set -euo pipefail

mode="${1:?mode required: switch|direct}"
ranks="${2:?rank count required}"
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
topomux="$script_dir/../../tools/topomux"

case "$mode" in
  switch|direct) ;;
  *) echo "unknown mode: $mode" >&2; exit 1 ;;
esac

# Ranks fill the three FPGAs of a node before the next node, like the Slurm allocation.
links=$("$topomux" "$mode" "$ranks" --backend hardware --platform n2u280)
echo "$mode links: $links"
changeFPGAlinksXilinx $links
