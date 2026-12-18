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
#   ETHERNET_FLOW_XOS_HW      .xo paths of the hw kernels of both ports
#   ETHERNET_FLOW_XOS_HW_EMU  .xo paths of the hw_emu kernels of both ports
#   ETHERNET_FLOW_XO_SW_EMU   .xo path of the sw_emu kernel
#   ETHERNET_FLOW_SWITCH      path of the software switch binary
#   ETHERNET_FLOW_TOPOMUX     pinned topomux launcher that lays out emulated and hardware links
#   ETHERNET_FLOW_DPI_SRC     path of the DPI-C source the hw_emu link needs through --vivado.prop
#   ETHERNET_FLOW_INCLUDE     -I flag of the host API and the frame helpers of HLS kernels
#   ETHERNET_FLOW_HEADER      path of the public EthernetFlow.hpp entry point
#   ETHERNET_FLOW_HEADERS     host headers for build prerequisites
#   ETHERNET_FLOW_FRAME_HEADER path of EthernetFlowFrame.hpp as a prerequisite of the kernel builds
#
# Exported targets, each runs the library Makefile:
#   ethernet_flow_hw, ethernet_flow_hw_emu, ethernet_flow_sw_emu, ethernet_flow_switch
#
# Build parameters carry the ETHERNET_FLOW_ prefix, so they never collide with variables of the application.
# The library Makefile receives them without the prefix, the README lists them by the questions they answer.
#

ifndef ETHERNET_FLOW_DIR
  $(error ETHERNET_FLOW_DIR must be set before including ethernet_flow.mk)
endif

ETHERNET_FLOW_BUILD_DIR ?= $(ETHERNET_FLOW_DIR)/build

ETHERNET_FLOW_XOS_HW     := $(ETHERNET_FLOW_BUILD_DIR)/ethernet_flow_hw_0.xo \
                            $(ETHERNET_FLOW_BUILD_DIR)/ethernet_flow_hw_1.xo
ETHERNET_FLOW_XOS_HW_EMU := $(ETHERNET_FLOW_BUILD_DIR)/ethernet_flow_hw_emu_0.xo \
                            $(ETHERNET_FLOW_BUILD_DIR)/ethernet_flow_hw_emu_1.xo
ETHERNET_FLOW_XO_SW_EMU  := $(ETHERNET_FLOW_BUILD_DIR)/ethernet_flow_sw_emu.xo
ETHERNET_FLOW_SWITCH     := $(ETHERNET_FLOW_BUILD_DIR)/ethernet_switch
ETHERNET_FLOW_TOPOMUX    := $(ETHERNET_FLOW_DIR)/tools/topomux
ETHERNET_FLOW_DPI_SRC    := $(ETHERNET_FLOW_DIR)/rtl/mac/stub/ethernet_flow_dpi.c
ETHERNET_FLOW_INCLUDE    := -I$(ETHERNET_FLOW_DIR)/include
ETHERNET_FLOW_HEADER     := $(ETHERNET_FLOW_DIR)/include/EthernetFlow.hpp
ETHERNET_FLOW_HEADERS    := $(ETHERNET_FLOW_HEADER) \
                            $(ETHERNET_FLOW_DIR)/host/cpp/common/EthernetFlow.hpp \
                            $(ETHERNET_FLOW_DIR)/host/cpp/xrt/Registers.hpp
ETHERNET_FLOW_FRAME_HEADER := $(ETHERNET_FLOW_DIR)/include/EthernetFlowFrame.hpp

# The board file sets the part, the MAC sites, the transceivers and the clocks, so they are no application parameters.
ETHERNET_FLOW_PARAMETERS := BOARD PLATFORM FEC MAX_FRAME PAUSE_PRIORITY RX_FILTER RX_FILTER_GROUPS \
                            RX_FIFO_SIZE TX_FIFO_SIZE PAUSE_QUANTA PAUSE_REFRESH RX_FIFO_PROG_FULL RX_FIFO_PROG_EMPTY \
                            OWN_ADDRESS_0 OWN_ADDRESS_1

ETHERNET_FLOW_MAKE_ARGS := BUILD_DIR=$(ETHERNET_FLOW_BUILD_DIR) \
                           $(foreach parameter,$(ETHERNET_FLOW_PARAMETERS),$(if $(ETHERNET_FLOW_$(parameter)),$(parameter)=$(ETHERNET_FLOW_$(parameter))))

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
