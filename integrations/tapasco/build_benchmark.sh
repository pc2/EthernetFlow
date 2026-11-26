#!/usr/bin/env bash
#SBATCH --partition=normal
#SBATCH --account=hpc-prf-devccl
#SBATCH --time=08:00:00
#SBATCH --cpus-per-task=8
#SBATCH --mem=128G
set -euo pipefail

if [[ -z ${SLURM_JOB_ID:-} ]]; then
    echo "Submit this build script through Slurm with the EthernetFlow and TaPaSCo source directories as arguments." >&2
    exit 1
fi
source_root=$(cd -- "${1:?Specify the EthernetFlow source directory.}" && pwd)
tapasco_source=$(cd -- "${2:?Specify the patched TaPaSCo source directory.}" && pwd)
work="$source_root/build/tapasco-benchmark-$SLURM_JOB_ID"
if [[ -e "$work" ]]; then
    echo "The build directory already exists: $work" >&2
    exit 1
fi
mkdir -p -- "$work/source/test" "$work/source/integrations"
cp -a -- "$source_root/include" "$source_root/rtl" "$work/source/"
cp -a -- "$source_root/test/hls" "$source_root/test/scripts" "$work/source/test/"
cp -a -- "$source_root/integrations/tapasco" "$work/source/integrations/"
cp -a -- "$tapasco_source/toolflow/vivado" "$work/vivado"
cd "$work"
exec > >(tee build.log) 2>&1
if ! type module >/dev/null 2>&1; then
    source "${LMOD_DIR:-/opt/software/pc2/lmod/9.4/libexec}/../init/bash"
fi
module reset
module load fpga/tapasco/v80_tapasco_2026-08-31_a6263a01ba53
export XILINX_LOCAL_USER_DATA=no
export TAPASCO_HOME_TCL="$work/vivado"
export TAPASCO_WORK_DIR="$work"
export MYVIVADO="$TAPASCO_HOME_TCL/common"
export XILINX_PATH="$TAPASCO_HOME_TCL/common"

printf 'TaPaSCo module: %s\nWork directory: %s\n' "$TAPASCO_VERSION" "$work"
tclsh "$work/source/integrations/tapasco/prepare_benchmark.tcl" "$work"
bash "$work/source/test/scripts/check_kernels.sh" "$work/kernel-csim"
for kernel in eth_send_1024 eth_recv_1024; do
    tapasco --maxThreads 8 hls "$kernel" -p v80 -a axi4mm
done
tapasco --maxThreads 8 --jobsFile "$work/compose.json"
rg --files --hidden "$work/compose" | rg '\.(pdi|dcp|rpt)$|/(timing|utilization)\.txt$' > artifacts.txt
echo "Build completed, inspect $work/artifacts.txt and the timing reports before loading the image."
