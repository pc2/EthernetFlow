#!/usr/bin/env bash
set -euo pipefail

# Jacamar runs this before the job shell exports CI variables without the CUSTOM_ENV_ prefix.
RUN_RANKS="${CUSTOM_ENV_RUN_RANKS-${RUN_RANKS:-}}"
TEST="${CUSTOM_ENV_TEST-${TEST:-}}"
PC2_ACCOUNT="${CUSTOM_ENV_PC2_ACCOUNT-${PC2_ACCOUNT:-}}"
PC2_VITIS_EXCLUDE_NODES="${CUSTOM_ENV_PC2_VITIS_EXCLUDE_NODES-${PC2_VITIS_EXCLUDE_NODES:-}}"
FIXED_LINKS="${CUSTOM_ENV_FIXED_LINKS-${FIXED_LINKS:-0}}"
PC2_FIXED_LINKS_NODES="${CUSTOM_ENV_PC2_FIXED_LINKS_NODES-${PC2_FIXED_LINKS_NODES:-}}"

case "${RUN_RANKS:-}" in
  ''|*[!0-9]*|0) echo "invalid RUN_RANKS: ${RUN_RANKS:-}" >&2; exit 1 ;;
esac
: "${PC2_ACCOUNT:?missing PC2_ACCOUNT}"
# Fixed links cases run only on the nodes cabled to the Ethernet switch, the other cases avoid the excluded nodes.
if [[ "$FIXED_LINKS" == 1 ]]; then
  node_args="-w ${PC2_FIXED_LINKS_NODES:?missing PC2_FIXED_LINKS_NODES}"
else
  node_args="-x ${PC2_VITIS_EXCLUDE_NODES:?missing PC2_VITIS_EXCLUDE_NODES}"
fi

# Multi node runs need three slots per node to match the optical topology.
tasks_per_node=$((RUN_RANKS < 3 ? RUN_RANKS : 3))
nodes=$(((RUN_RANKS + 2) / 3))
allocation_tasks=$((nodes * tasks_per_node))
walltime=00:30:00
if [[ "$TEST" == soak ]]; then walltime=01:00:00; fi
# All hardware jobs share the Ethernet switch, so one job name with a singleton dependency runs them one at a time.
# Jacamar puts its own job name in front of these parameters and sbatch takes the last one.
printf '{"args":"-A %s -p fpga -t %s -N %s -n %s --ntasks-per-node=%s --distribution=plane=%s --constraint=xilinx_u280_xrt2.16 %s -J ethernet-flow-hw --dependency=singleton","skip":false}\n' \
  "$PC2_ACCOUNT" "$walltime" "$nodes" "$allocation_tasks" "$tasks_per_node" "$tasks_per_node" \
  "$node_args"
