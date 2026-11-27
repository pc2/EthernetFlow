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
toolchain=${3:-2024.2}
if (( $# > 3 )) || [[ "$toolchain" != 2024.2 && "$toolchain" != 2025.1 ]]; then
    echo "Choose Vivado 2024.2 or 2025.1 as the optional third argument." >&2
    exit 1
fi
work=${ETHERNETFLOW_BUILD_DIR:-"$source_root/build/tapasco-benchmark-$SLURM_JOB_ID"}
work=$(realpath -m -- "$work")
if [[ -e "$work" ]]; then
    echo "The build directory already exists: $work" >&2
    exit 1
fi
mkdir -p -- "$work/source/benchmarks/images" "$work/source/integrations" "$work/source/tests"
cp -a -- "$source_root/include" "$source_root/rtl" "$work/source/"
cp -a -- "$source_root/benchmarks/kernels" "$work/source/benchmarks/"
cp -a -- "$source_root/benchmarks/images/tapasco" "$work/source/benchmarks/images/"
cp -a -- "$source_root/tests/hls" "$work/source/tests/"
cp -a -- "$source_root/integrations/tapasco" "$work/source/integrations/"
cp -- "$work/source/benchmarks/images/tapasco/compose.json" "$work/compose.json"
cp -a -- "$tapasco_source/toolflow/vivado" "$work/vivado"
cp -- "$work/source/integrations/tapasco/plugin/loader.tcl" "$work/vivado/platform/v80/plugins/ethernetflow.tcl"
cp -- "$work/source/benchmarks/images/tapasco/loader.tcl" "$work/vivado/platform/v80/plugins/ethernetflow_benchmark.tcl"
cd "$work"
exec > >(tee build.log) 2>&1
if ! type module >/dev/null 2>&1; then
    source "${LMOD_DIR:-/opt/software/pc2/lmod/9.4/libexec}/../init/bash"
fi
module reset
module load fpga/tapasco/v80_tapasco_2026-08-31_a6263a01ba53
module load "fpga/xilinx/vitis/${toolchain#20}"
export XILINX_LOCAL_USER_DATA=no
export TAPASCO_HOME_TCL="$work/vivado"
export TAPASCO_WORK_DIR="$work"
export MYVIVADO="$TAPASCO_HOME_TCL/common"
export XILINX_PATH="$TAPASCO_HOME_TCL/common"

printf 'TaPaSCo module: %s\nWork directory: %s\n' "$TAPASCO_VERSION" "$work"
vivado -version > toolchain.txt 2>&1
if ! grep -Eqi "^Vivado v${toolchain//./\\.}([ .]|$)" toolchain.txt; then
    echo "The loaded Vivado version does not match $toolchain, inspect $work/toolchain.txt." >&2
    exit 1
fi
cat toolchain.txt
tclsh "$work/source/benchmarks/images/tapasco/prepare_kernels.tcl" "$work"
bash "$work/source/tests/hls/check_kernels.sh" "$work/kernel-csim"
for kernel in eth_send_1024 eth_recv_1024; do
    tapasco --maxThreads 8 hls "$kernel" -p v80 -a axi4mm
done
tapasco --maxThreads 8 --jobsFile "$work/compose.json"
find "$work/compose" -type f \( -name '*.pdi' -o -name '*.dcp' -o -name '*.rpt' -o -name timing.txt -o -name utilization.txt \) > artifacts.txt
echo "Build completed, inspect $work/artifacts.txt and the timing reports before loading the image."
