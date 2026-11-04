#
# Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
# SPDX-License-Identifier: MIT
#
# Alveo U280 with the XDMA platform.
PART     ?= xcu280-fsvh2892-2L-e
PLATFORM ?= xilinx_u280_gen3x16_xdma_1_202211_1

# One MAC site and one GT quad per QSFP port.
CMAC_CORE_0 ?= CMACE4_X0Y5
GT_GROUP_0  ?= X0Y40~X0Y43
CMAC_CORE_1 ?= CMACE4_X0Y6
GT_GROUP_1  ?= X0Y44~X0Y47

# Reference clock of the QSFP cages and free running clock of the platform in MHz.
GT_REF_CLK ?= 156.25
INIT_CLK   ?= 100
