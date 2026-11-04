#!/usr/bin/bash
module reset

export XILINX_LOCAL_USER_DATA=no
export XILINXD_LICENSE_FILE="27000@kiso.uni-paderborn.de"
export LM_LICENSE_FILE="27000@kiso.uni-paderborn.de"
export ETHERNET_FLOW_PLATFORM="xilinx_u280_gen3x16_xdma_1_202211_1"

ml fpga
ml xilinx/xrt/2.16
ml changeFPGAlinks

ml devel
ml CMake/4.0.3-GCCcore-14.3.0

ml toolchain
ml gompi/2025b
