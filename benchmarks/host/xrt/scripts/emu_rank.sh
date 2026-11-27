#!/usr/bin/env bash
# emu_rank.sh <build_dir> <sw_emu|hw_emu> [host args...]
# Invoked by mpirun, runs the host of one rank in its own directory under the links directory,
# so every emulator instance keeps its run files and temporary files apart.
set -euo pipefail

build_dir="${1:?usage: emu_rank.sh <build_dir> <sw_emu|hw_emu> [host args...]}"
target="${2:?usage: emu_rank.sh <build_dir> <sw_emu|hw_emu> [host args...]}"
shift 2

rank="${OMPI_COMM_WORLD_RANK:-${PMIX_RANK:-${PMI_RANK:-${SLURM_PROCID:-0}}}}"
rank_dir="$ETHERNET_FLOW_PIPE_DIR/rank$rank"
mkdir -p "$rank_dir/tmp"
ln -sf "$build_dir/ethernet_flow_test_$target.xclbin" "$rank_dir/"
ln -sf "$build_dir/emconfig.json" "$rank_dir/"
ln -sf "$build_dir/host_ethernet_flow_test" "$rank_dir/"

export TMPDIR="$rank_dir/tmp" TMP="$rank_dir/tmp" TEMP="$rank_dir/tmp"
export SDACCEL_EM_RUN_DIR="$rank_dir"
cd "$rank_dir"
printf 'emulation rank %s: cwd=%s\n' "$rank" "$PWD" >&2
exec ./host_ethernet_flow_test -p "ethernet_flow_test_$target.xclbin" "$@"
