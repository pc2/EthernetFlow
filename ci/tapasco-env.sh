if ! type module >/dev/null 2>&1; then
    source /opt/software/pc2/lmod/9.4/init/bash
fi
module reset
module load fpga/tapasco/v80_tapasco_2026-08-31_a6263a01ba53
toolchain=${TOOLCHAIN:-2025.1}
case "$toolchain" in 2024.2|2025.1) ;; *) echo "Unsupported toolchain: $toolchain" >&2; exit 1 ;; esac
module load "fpga/xilinx/vitis/${toolchain#20}"
module load devel/protobuf/31.1-GCCcore-14.3.0
module load lang/Python/3.13.5-GCCcore-14.3.0
export XILINX_LOCAL_USER_DATA=no
