#
# Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
# SPDX-License-Identifier: MIT
#
# EthernetFlow Make integration fragment.
#
# Include this in your application Makefile:
#
#   ETHERNET_FLOW_DIR := /path/to/EthernetFlow
#   include $(ETHERNET_FLOW_DIR)/ethernet_flow.mk
#
# Exported variables:
#   ETHERNET_FLOW_XOS_HW      - .xo paths for hw kernels (both instances)
#   ETHERNET_FLOW_XOS_HW_EMU  - .xo paths for hw_emu kernels (both instances)
#   ETHERNET_FLOW_XO_SW_EMU   - .xo path for sw_emu kernel
#   ETHERNET_FLOW_SWITCH      - path of the software switch binary
#   ETHERNET_FLOW_TOPOMUX     - pinned topomux launcher that lays out emulated and hardware links
#   ETHERNET_FLOW_DPI_SRC     - path to DPI-C source (needed for hw_emu xclbin via --vivado.prop)
#   ETHERNET_FLOW_INCLUDE     - -I flag for host compilation (EthernetFlow.hpp)
#   ETHERNET_FLOW_HEADER      - full path to EthernetFlow.hpp (use as a Make prerequisite)
#
# Exported targets (delegate to library Makefile, forwarding all ETHERNET_FLOW_* variables):
#   ethernet_flow_hw          - build hw kernels
#   ethernet_flow_hw_emu      - build hw_emu kernels
#   ethernet_flow_sw_emu      - build sw_emu kernel
#   ethernet_flow_switch      - build the software switch
#

ifndef ETHERNET_FLOW_DIR
  $(error ETHERNET_FLOW_DIR must be set before including ethernet_flow.mk)
endif

ETHERNET_FLOW_BUILD_DIR ?= $(ETHERNET_FLOW_DIR)/build

# Paths to kernel artifacts (built by the library Makefile)
ETHERNET_FLOW_XOS_HW     := $(ETHERNET_FLOW_BUILD_DIR)/ethernet_flow_hw_0.xo \
                            $(ETHERNET_FLOW_BUILD_DIR)/ethernet_flow_hw_1.xo
ETHERNET_FLOW_XOS_HW_EMU := $(ETHERNET_FLOW_BUILD_DIR)/ethernet_flow_hw_emu_0.xo \
                            $(ETHERNET_FLOW_BUILD_DIR)/ethernet_flow_hw_emu_1.xo
ETHERNET_FLOW_XO_SW_EMU  := $(ETHERNET_FLOW_BUILD_DIR)/ethernet_flow_sw_emu.xo
ETHERNET_FLOW_SWITCH     := $(ETHERNET_FLOW_BUILD_DIR)/ethernet_switch
ETHERNET_FLOW_TOPOMUX    := $(ETHERNET_FLOW_DIR)/tools/topomux

# DPI-C source required when linking an hw_emu xclbin that includes the MAC stub
ETHERNET_FLOW_DPI_SRC := $(ETHERNET_FLOW_DIR)/rtl/mac/stub/ethernet_flow_dpi.c

# Host-side API include path and header file (header is exposed so consumers
# can list it as a prerequisite for their host build rule)
ETHERNET_FLOW_INCLUDE := -I$(ETHERNET_FLOW_DIR)/include
ETHERNET_FLOW_HEADER  := $(ETHERNET_FLOW_DIR)/include/EthernetFlow.hpp

# Forward relevant variables to the library Makefile so consumer overrides
# (PADDING_MODE, RS_FEC, PLATFORM, PART, ...) propagate.
ETHERNET_FLOW_MAKE_ARGS := BUILD_DIR=$(ETHERNET_FLOW_BUILD_DIR)
ifdef BOARD
  ETHERNET_FLOW_MAKE_ARGS += BOARD=$(BOARD)
endif
ifdef PLATFORM
  ETHERNET_FLOW_MAKE_ARGS += PLATFORM=$(PLATFORM)
endif
ifdef PART
  ETHERNET_FLOW_MAKE_ARGS += PART=$(PART)
endif
ifdef PADDING_MODE
  ETHERNET_FLOW_MAKE_ARGS += PADDING_MODE=$(PADDING_MODE)
endif
ifdef RS_FEC
  ETHERNET_FLOW_MAKE_ARGS += RS_FEC=$(RS_FEC)
endif
ifdef PAUSE_QUANTA
  ETHERNET_FLOW_MAKE_ARGS += PAUSE_QUANTA=$(PAUSE_QUANTA)
endif
ifdef PAUSE_REFRESH
  ETHERNET_FLOW_MAKE_ARGS += PAUSE_REFRESH=$(PAUSE_REFRESH)
endif
ifdef PAUSE_PRIORITY
  ETHERNET_FLOW_MAKE_ARGS += PAUSE_PRIORITY=$(PAUSE_PRIORITY)
endif
ifdef RX_FILTER
  ETHERNET_FLOW_MAKE_ARGS += RX_FILTER=$(RX_FILTER)
endif
ifdef RX_FILTER_GROUPS
  ETHERNET_FLOW_MAKE_ARGS += RX_FILTER_GROUPS=$(RX_FILTER_GROUPS)
endif
ifdef RX_FIFO_SIZE
  ETHERNET_FLOW_MAKE_ARGS += RX_FIFO_SIZE=$(RX_FIFO_SIZE)
endif
ifdef RX_FIFO_PROG_FULL
  ETHERNET_FLOW_MAKE_ARGS += RX_FIFO_PROG_FULL=$(RX_FIFO_PROG_FULL)
endif
ifdef RX_FIFO_PROG_EMPTY
  ETHERNET_FLOW_MAKE_ARGS += RX_FIFO_PROG_EMPTY=$(RX_FIFO_PROG_EMPTY)
endif
ifdef TX_FIFO_SIZE
  ETHERNET_FLOW_MAKE_ARGS += TX_FIFO_SIZE=$(TX_FIFO_SIZE)
endif
ifdef INIT_CLK
  ETHERNET_FLOW_MAKE_ARGS += INIT_CLK=$(INIT_CLK)
endif
ifdef CMAC_VERSION
  ETHERNET_FLOW_MAKE_ARGS += CMAC_VERSION=$(CMAC_VERSION)
endif

.PHONY: ethernet_flow_hw ethernet_flow_hw_emu ethernet_flow_sw_emu ethernet_flow_switch

ethernet_flow_hw:
	$(MAKE) -C $(ETHERNET_FLOW_DIR) ethernet_hw $(ETHERNET_FLOW_MAKE_ARGS)
$(ETHERNET_FLOW_XOS_HW): ethernet_flow_hw ;

ethernet_flow_hw_emu:
	$(MAKE) -C $(ETHERNET_FLOW_DIR) ethernet_hw_emu $(ETHERNET_FLOW_MAKE_ARGS)
$(ETHERNET_FLOW_XOS_HW_EMU): ethernet_flow_hw_emu ;

ethernet_flow_sw_emu:
	$(MAKE) -C $(ETHERNET_FLOW_DIR) ethernet_sw_emu $(ETHERNET_FLOW_MAKE_ARGS)
$(ETHERNET_FLOW_XO_SW_EMU): ethernet_flow_sw_emu ;

ethernet_flow_switch:
	$(MAKE) -C $(ETHERNET_FLOW_DIR) ethernet_switch $(ETHERNET_FLOW_MAKE_ARGS)
$(ETHERNET_FLOW_SWITCH): ethernet_flow_switch ;
