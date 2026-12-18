#
# Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
# SPDX-License-Identifier: MIT
#
# EthernetFlow library build.
# Produces .xo kernels for three execution modes:
#   hw      : real CMAC with GT transceivers
#   hw_emu  : RTL with a DPI-C MAC stub using named pipes
#   sw_emu  : HLS pipe kernel replacing the MAC
# and the software switch that connects emulated ports.
#
# Supports out-of-tree builds via BUILD_DIR override.
#

# The source root contains the shared RTL and board definitions.
ETHERNET_FLOW_DIR := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))/../..)
BUILD_DIR         ?= $(ETHERNET_FLOW_DIR)/build

.PHONY: all ethernet_hw ethernet_hw_emu ethernet_sw_emu ethernet_switch clean

all: ethernet_hw ethernet_hw_emu ethernet_sw_emu ethernet_switch

# CMAC IP Core Version
CMAC_VERSION ?= 3.1

# The board file holds the part, the platform, the MAC sites, the GT quads and the clocks.
BOARD ?= u280
include $(ETHERNET_FLOW_DIR)/boards/$(BOARD)/board.mk

# FEC mode at reset, none or rs528 for RS(528,514), the mode value is the register value of the host API.
FEC ?= rs528
ifeq ($(FEC),none)
  FEC_MODE := 0
else ifeq ($(FEC),rs528)
  FEC_MODE := 1
else
  $(error FEC must be none or rs528)
endif

# Longest transmitted frame at reset in bytes without the frame check sequence, the PC2 Ethernet switch passes 9216.
MAX_FRAME ?= 9216
ifneq ($(shell [ "$(MAX_FRAME)" -ge 64 ] 2>/dev/null && [ "$(MAX_FRAME)" -le 16383 ] && echo ok),ok)
  $(error MAX_FRAME must be a number from 64 to 16383)
endif

# A sent pause frame asks for PAUSE_QUANTA times 512 bit times and is repeated after PAUSE_REFRESH quanta.
PAUSE_QUANTA  ?= 65535
PAUSE_REFRESH ?= 32767
ifneq ($(shell [ "$(PAUSE_QUANTA)" -ge 1 ] 2>/dev/null && [ "$(PAUSE_QUANTA)" -le 65535 ] && [ "$(PAUSE_REFRESH)" -ge 1 ] && [ "$(PAUSE_REFRESH)" -lt "$(PAUSE_QUANTA)" ] && echo ok),ok)
  $(error PAUSE_QUANTA must be a number from 1 to 65535 and PAUSE_REFRESH a smaller positive number)
endif

# Pause class at reset, global for 802.3x pause or a priority from 0 to 7 for priority flow control.
# The class value is 0 for global pause and 8 plus the priority for priority flow control.
# The PC2 Ethernet switch runs its FPGA ports lossless on priority 3.
PAUSE_PRIORITY ?= 3
ifeq ($(PAUSE_PRIORITY),global)
  PAUSE_CLASS := 0
else ifneq ($(filter $(PAUSE_PRIORITY),0 1 2 3 4 5 6 7),)
  PAUSE_CLASS := $(shell echo $$(( 8 + $(PAUSE_PRIORITY) )))
else
  $(error PAUSE_PRIORITY must be global or a priority from 0 to 7)
endif

# Receive address filter state at reset and the number of group entries.
RX_FILTER ?= 1
ifeq ($(filter $(RX_FILTER),0 1),)
  $(error RX_FILTER must be 0 or 1)
endif
RX_FILTER_GROUPS ?= 32
ifneq ($(shell [ "$(RX_FILTER_GROUPS)" -ge 1 ] 2>/dev/null && [ "$(RX_FILTER_GROUPS)" -le 64 ] && echo ok),ok)
  $(error RX_FILTER_GROUPS must be a number from 1 to 64)
endif

# Own unicast address of each port at reset, for example 0x020000000001, zero leaves the port without one.
# A port with an address accepts frames for it and sends its pause frames from it without host configuration.
# The address is a hex number with 0x or a decimal one, it must fit 48 bits and must not be a group address.
# It becomes twelve hex digits, an invalid address becomes empty.
own_address = $(shell echo '$(1)' | grep -qxE '0[xX][0-9a-fA-F]{1,12}|0|[1-9][0-9]*' && a=$$(( $(1) )) && \
                [ "$$a" -lt 281474976710656 ] && [ $$(( (a >> 40) & 1 )) -eq 0 ] && printf '%012x' "$$a")
OWN_ADDRESS_0 ?= 0
OWN_ADDRESS_1 ?= 0
OWN_ADDRESS_HEX_0 := $(call own_address,$(OWN_ADDRESS_0))
OWN_ADDRESS_HEX_1 := $(call own_address,$(OWN_ADDRESS_1))
ifeq ($(OWN_ADDRESS_HEX_0),)
  $(error OWN_ADDRESS_0 must be a unicast address below 2^48 such as 0x020000000001)
endif
ifeq ($(OWN_ADDRESS_HEX_1),)
  $(error OWN_ADDRESS_1 must be a unicast address below 2^48 such as 0x020000000001)
endif

# Stream width in bytes and FIFO sizes in bytes.
STREAM_WIDTH := 64
# The RX FIFO reserves a maximum frame, the count latency and the pending admission beat.
MAX_FRAME_BEATS := 153

# Every received beat after a pause request needs room above the request threshold.
# Through the PC2 Ethernet switch up to 592 beats arrived after a request at 9000 bytes, the defaults leave 1024 beats.
RX_FIFO_SIZE ?= 131072
ifneq ($(shell n=$(RX_FIFO_SIZE); [ "$$n" -ge 32768 ] 2>/dev/null && [ "$$n" -le 4194304 ] && [ $$((n & (n - 1))) -eq 0 ] && echo ok),ok)
  $(error RX_FIFO_SIZE must be a power of two from 32768 to 4194304 bytes)
endif
RX_FIFO_DEPTH := $(shell echo $$(( $(RX_FIFO_SIZE) / $(STREAM_WIDTH) )))
RX_FIFO_DEPTH_LOG2 := $(shell n=$(RX_FIFO_DEPTH); l=0; while [ $$n -gt 1 ]; do n=$$((n / 2)); l=$$((l + 1)); done; echo $$l)
RX_FIFO_PROG_FULL ?= $(shell echo $$(( $(RX_FIFO_DEPTH) / 2 )))
RX_FIFO_PROG_EMPTY ?= $(shell echo $$(( $(RX_FIFO_DEPTH) / 8 )))
ifneq ($(shell [ "$(RX_FIFO_PROG_EMPTY)" -ge 8 ] 2>/dev/null && [ "$(RX_FIFO_PROG_EMPTY)" -lt "$(RX_FIFO_PROG_FULL)" ] && [ "$(RX_FIFO_PROG_FULL)" -le $$(( $(RX_FIFO_DEPTH) - 2 * $(MAX_FRAME_BEATS) )) ] && echo ok),ok)
  $(error RX_FIFO_PROG_EMPTY must be at least 8 and below RX_FIFO_PROG_FULL, which must leave two maximum frames of $(MAX_FRAME_BEATS) beats below the depth of $(RX_FIFO_DEPTH) beats)
endif

# The TX FIFO starts a frame before its last beat when it runs almost full, so it must hold the largest transmit limit of 16383 bytes twice.
TX_FIFO_SIZE ?= 32768
ifneq ($(shell n=$(TX_FIFO_SIZE); [ "$$n" -ge 32768 ] 2>/dev/null && [ "$$n" -le 4194304 ] && [ $$((n & (n - 1))) -eq 0 ] && echo ok),ok)
  $(error TX_FIFO_SIZE must be a power of two from 32768 to 4194304 bytes)
endif
TX_FIFO_DEPTH := $(shell echo $$(( $(TX_FIFO_SIZE) / $(STREAM_WIDTH) )))
TX_FIFO_DEPTH_LOG2 := $(shell n=$(TX_FIFO_DEPTH); l=0; while [ $$n -gt 1 ]; do n=$$((n / 2)); l=$$((l + 1)); done; echo $$l)

# ---------------------------------------------------------------------------
# IP creation
#   The create_*_ip.tcl scripts write to ./ip_creation/ relative to CWD,
#   so we cd into $(BUILD_DIR) before invoking vivado.
# ---------------------------------------------------------------------------

$(BUILD_DIR):
	mkdir -p $@

# The CMAC IP holds the pause source, so a changed own address of its port regenerates it.
$(BUILD_DIR)/ip_creation/.own_address_%: FORCE
	mkdir -p $(@D)
	printf '%s\n' '$(OWN_ADDRESS_HEX_$*)' > $@.tmp
	if ! cmp -s $@.tmp $@; then mv $@.tmp $@; else rm -f $@.tmp; fi

$(BUILD_DIR)/ip_creation/cmac_usplus_0/cmac_usplus_0.xci: $(ETHERNET_FLOW_DIR)/integrations/vitis/tcl/create_cmac_ip.tcl $(BUILD_DIR)/ip_creation/.own_address_0 | $(BUILD_DIR)
	mkdir -p $(BUILD_DIR)/ip_creation
	rm -rf $(BUILD_DIR)/ip_creation/cmac_usplus_0
	cd $(BUILD_DIR) && vivado -mode batch -source $< -tclargs $(PART) 0 $(CMAC_CORE_0) $(GT_GROUP_0) $(GT_REF_CLK) $(INIT_CLK) $(CMAC_VERSION) 0x$(OWN_ADDRESS_HEX_0)

$(BUILD_DIR)/ip_creation/cmac_usplus_1/cmac_usplus_1.xci: $(ETHERNET_FLOW_DIR)/integrations/vitis/tcl/create_cmac_ip.tcl $(BUILD_DIR)/ip_creation/.own_address_1 | $(BUILD_DIR)
	mkdir -p $(BUILD_DIR)/ip_creation
	rm -rf $(BUILD_DIR)/ip_creation/cmac_usplus_1
	cd $(BUILD_DIR) && vivado -mode batch -source $< -tclargs $(PART) 1 $(CMAC_CORE_1) $(GT_GROUP_1) $(GT_REF_CLK) $(INIT_CLK) $(CMAC_VERSION) 0x$(OWN_ADDRESS_HEX_1)

# ---------------------------------------------------------------------------
# Verilog templating and define generation
# ---------------------------------------------------------------------------

$(BUILD_DIR)/rtl/ethernet_flow_0.v: $(ETHERNET_FLOW_DIR)/integrations/vitis/rtl/ethernet_flow.v.template.v
	mkdir -p $(BUILD_DIR)/rtl
	cp $< $@
	sed -i 's/@@@instance@@@/0/g' $@

$(BUILD_DIR)/rtl/ethernet_flow_1.v: $(ETHERNET_FLOW_DIR)/integrations/vitis/rtl/ethernet_flow.v.template.v
	mkdir -p $(BUILD_DIR)/rtl
	cp $< $@
	sed -i 's/@@@instance@@@/1/g' $@

$(BUILD_DIR)/rtl/hw_emu/ethernet_flow_0.v: $(ETHERNET_FLOW_DIR)/integrations/vitis/rtl/ethernet_flow.v.template.v
	mkdir -p $(BUILD_DIR)/rtl/hw_emu
	cp $< $@
	sed -i 's/@@@instance@@@/0/g' $@

$(BUILD_DIR)/rtl/hw_emu/ethernet_flow_1.v: $(ETHERNET_FLOW_DIR)/integrations/vitis/rtl/ethernet_flow.v.template.v
	mkdir -p $(BUILD_DIR)/rtl/hw_emu
	cp $< $@
	sed -i 's/@@@instance@@@/1/g' $@

# The define file follows the variables on the command line, not only the Makefile.
SETTINGS := $(RX_FIFO_DEPTH):$(RX_FIFO_PROG_FULL):$(RX_FIFO_PROG_EMPTY):$(TX_FIFO_DEPTH):$(FEC_MODE):$(MAX_FRAME):$(PAUSE_QUANTA):$(PAUSE_REFRESH):$(PAUSE_CLASS):$(RX_FILTER):$(RX_FILTER_GROUPS):$(OWN_ADDRESS_HEX_0):$(OWN_ADDRESS_HEX_1)
SETTINGS_FILE := $(BUILD_DIR)/rtl/.settings

.PHONY: FORCE
FORCE:

$(SETTINGS_FILE): FORCE
	mkdir -p $(BUILD_DIR)/rtl
	printf '%s\n' '$(SETTINGS)' > $@.tmp
	if ! cmp -s $@.tmp $@; then mv $@.tmp $@; else rm -f $@.tmp; fi

# VPL compiles linked RTL kernels in a shared Verilog macro scope. Clear every
# setting first so another packaged kernel cannot select our layout.
$(BUILD_DIR)/rtl/ethernet_flow_define.v: $(ETHERNET_FLOW_DIR)/integrations/vitis/Makefile $(SETTINGS_FILE)
	mkdir -p $(BUILD_DIR)/rtl
	printf '%s\n' \
		"\`undef ETHERNET_FLOW_HW_EMU" \
		"\`undef ETHERNET_FLOW_RX_FIFO_DEPTH" \
		"\`undef ETHERNET_FLOW_RX_FIFO_DEPTH_LOG2" \
		"\`undef ETHERNET_FLOW_RX_FIFO_PROG_FULL" \
		"\`undef ETHERNET_FLOW_RX_FIFO_PROG_EMPTY" \
		"\`undef ETHERNET_FLOW_TX_FIFO_DEPTH" \
		"\`undef ETHERNET_FLOW_TX_FIFO_DEPTH_LOG2" \
		"\`undef ETHERNET_FLOW_FEC" \
		"\`undef ETHERNET_FLOW_MAX_FRAME" \
		"\`undef ETHERNET_FLOW_PAUSE_QUANTA" \
		"\`undef ETHERNET_FLOW_PAUSE_REFRESH" \
		"\`undef ETHERNET_FLOW_PAUSE_CLASS" \
		"\`undef ETHERNET_FLOW_RX_FILTER" \
		"\`undef ETHERNET_FLOW_RX_FILTER_GROUPS" \
		"\`undef ETHERNET_FLOW_OWN_ADDRESS_0" \
		"\`undef ETHERNET_FLOW_OWN_ADDRESS_1" \
		"\`define ETHERNET_FLOW_RX_FIFO_DEPTH $(RX_FIFO_DEPTH)" \
		"\`define ETHERNET_FLOW_RX_FIFO_DEPTH_LOG2 $(RX_FIFO_DEPTH_LOG2)" \
		"\`define ETHERNET_FLOW_RX_FIFO_PROG_FULL $(RX_FIFO_PROG_FULL)" \
		"\`define ETHERNET_FLOW_RX_FIFO_PROG_EMPTY $(RX_FIFO_PROG_EMPTY)" \
		"\`define ETHERNET_FLOW_TX_FIFO_DEPTH $(TX_FIFO_DEPTH)" \
		"\`define ETHERNET_FLOW_TX_FIFO_DEPTH_LOG2 $(TX_FIFO_DEPTH_LOG2)" \
		"\`define ETHERNET_FLOW_FEC 4'd$(FEC_MODE)" \
		"\`define ETHERNET_FLOW_MAX_FRAME 14'd$(MAX_FRAME)" \
		"\`define ETHERNET_FLOW_PAUSE_QUANTA 16'd$(PAUSE_QUANTA)" \
		"\`define ETHERNET_FLOW_PAUSE_REFRESH 16'd$(PAUSE_REFRESH)" \
		"\`define ETHERNET_FLOW_PAUSE_CLASS 4'd$(PAUSE_CLASS)" \
		"\`define ETHERNET_FLOW_RX_FILTER 1'b$(RX_FILTER)" \
		"\`define ETHERNET_FLOW_RX_FILTER_GROUPS $(RX_FILTER_GROUPS)" \
		"\`define ETHERNET_FLOW_OWN_ADDRESS_0 48'h$(OWN_ADDRESS_HEX_0)" \
		"\`define ETHERNET_FLOW_OWN_ADDRESS_1 48'h$(OWN_ADDRESS_HEX_1)" > $@

$(BUILD_DIR)/rtl/hw/ethernet_flow_define.v: $(BUILD_DIR)/rtl/ethernet_flow_define.v
	mkdir -p $(BUILD_DIR)/rtl/hw
	cp $< $@

$(BUILD_DIR)/rtl/hw_emu/ethernet_flow_define.v: $(BUILD_DIR)/rtl/ethernet_flow_define.v
	mkdir -p $(BUILD_DIR)/rtl/hw_emu
	cp $< $@
	echo "\`define ETHERNET_FLOW_HW_EMU" >> $@

# ---------------------------------------------------------------------------
# RTL source lists (for dependency tracking)
# ---------------------------------------------------------------------------

RTL_STATIC := $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_application_monitor.v \
              $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_control_s_axi.v \
              $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_configuration.v \
              $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_drp.v \
              $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_filter.v \
              $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_io.v \
              $(ETHERNET_FLOW_DIR)/rtl/mac/cmac_usplus/ethernet_flow_link.v \
              $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_monitor.v \
              $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_padding.v \
              $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_pause.v \
              $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_register_slice.v \
              $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_sync_bus.v \
              $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_tx_guard.v

RTL_HW_SRC_0 := $(RTL_STATIC) \
                $(ETHERNET_FLOW_DIR)/rtl/mac/cmac_usplus/ethernet_flow_reset.v \
                $(BUILD_DIR)/rtl/ethernet_flow_0.v \
                $(BUILD_DIR)/rtl/hw/ethernet_flow_define.v \
                $(BUILD_DIR)/ip_creation/cmac_usplus_0/cmac_usplus_0.xci \
                $(ETHERNET_FLOW_DIR)/boards/$(BOARD)/cmac_usplus_0.xdc

RTL_HW_SRC_1 := $(RTL_STATIC) \
                $(ETHERNET_FLOW_DIR)/rtl/mac/cmac_usplus/ethernet_flow_reset.v \
                $(BUILD_DIR)/rtl/ethernet_flow_1.v \
                $(BUILD_DIR)/rtl/hw/ethernet_flow_define.v \
                $(BUILD_DIR)/ip_creation/cmac_usplus_1/cmac_usplus_1.xci \
                $(ETHERNET_FLOW_DIR)/boards/$(BOARD)/cmac_usplus_1.xdc

RTL_HW_EMU_SRC_0 := $(RTL_STATIC) \
                    $(ETHERNET_FLOW_DIR)/rtl/mac/stub/ethernet_flow_cmac_stub.sv \
                    $(BUILD_DIR)/rtl/hw_emu/ethernet_flow_0.v \
                    $(BUILD_DIR)/rtl/hw_emu/ethernet_flow_define.v

RTL_HW_EMU_SRC_1 := $(RTL_STATIC) \
                    $(ETHERNET_FLOW_DIR)/rtl/mac/stub/ethernet_flow_cmac_stub.sv \
                    $(BUILD_DIR)/rtl/hw_emu/ethernet_flow_1.v \
                    $(BUILD_DIR)/rtl/hw_emu/ethernet_flow_define.v

# ---------------------------------------------------------------------------
# Kernel packaging (hw)
# ---------------------------------------------------------------------------

ethernet_hw: $(BUILD_DIR)/ethernet_flow_hw_0.xo $(BUILD_DIR)/ethernet_flow_hw_1.xo

$(BUILD_DIR)/ethernet_flow_hw_0.xo: $(RTL_HW_SRC_0) $(ETHERNET_FLOW_DIR)/integrations/vitis/tcl/pack_kernel.tcl
	rm -rf $(BUILD_DIR)/ethernet_flow_hw_0_project
	mkdir -p $(BUILD_DIR)/ethernet_flow_hw_0_project
	cd $(BUILD_DIR)/ethernet_flow_hw_0_project && vivado -mode batch \
		-source $(ETHERNET_FLOW_DIR)/integrations/vitis/tcl/pack_kernel.tcl \
		-tclargs hw $(PART) 0 $(ETHERNET_FLOW_DIR) $(BUILD_DIR) $(BOARD)

$(BUILD_DIR)/ethernet_flow_hw_1.xo: $(RTL_HW_SRC_1) $(ETHERNET_FLOW_DIR)/integrations/vitis/tcl/pack_kernel.tcl
	rm -rf $(BUILD_DIR)/ethernet_flow_hw_1_project
	mkdir -p $(BUILD_DIR)/ethernet_flow_hw_1_project
	cd $(BUILD_DIR)/ethernet_flow_hw_1_project && vivado -mode batch \
		-source $(ETHERNET_FLOW_DIR)/integrations/vitis/tcl/pack_kernel.tcl \
		-tclargs hw $(PART) 1 $(ETHERNET_FLOW_DIR) $(BUILD_DIR) $(BOARD)

# ---------------------------------------------------------------------------
# Kernel packaging (hw_emu)
# ---------------------------------------------------------------------------

ethernet_hw_emu: $(BUILD_DIR)/ethernet_flow_hw_emu_0.xo $(BUILD_DIR)/ethernet_flow_hw_emu_1.xo

$(BUILD_DIR)/ethernet_flow_hw_emu_0.xo: $(RTL_HW_EMU_SRC_0) $(ETHERNET_FLOW_DIR)/integrations/vitis/tcl/pack_kernel.tcl
	rm -rf $(BUILD_DIR)/ethernet_flow_hw_emu_0_project
	mkdir -p $(BUILD_DIR)/ethernet_flow_hw_emu_0_project
	cd $(BUILD_DIR)/ethernet_flow_hw_emu_0_project && vivado -mode batch \
		-source $(ETHERNET_FLOW_DIR)/integrations/vitis/tcl/pack_kernel.tcl \
		-tclargs hw_emu $(PART) 0 $(ETHERNET_FLOW_DIR) $(BUILD_DIR) $(BOARD)

$(BUILD_DIR)/ethernet_flow_hw_emu_1.xo: $(RTL_HW_EMU_SRC_1) $(ETHERNET_FLOW_DIR)/integrations/vitis/tcl/pack_kernel.tcl
	rm -rf $(BUILD_DIR)/ethernet_flow_hw_emu_1_project
	mkdir -p $(BUILD_DIR)/ethernet_flow_hw_emu_1_project
	cd $(BUILD_DIR)/ethernet_flow_hw_emu_1_project && vivado -mode batch \
		-source $(ETHERNET_FLOW_DIR)/integrations/vitis/tcl/pack_kernel.tcl \
		-tclargs hw_emu $(PART) 1 $(ETHERNET_FLOW_DIR) $(BUILD_DIR) $(BOARD)

# ---------------------------------------------------------------------------
# HLS kernel packaging (sw_emu)
# ---------------------------------------------------------------------------

ethernet_sw_emu: $(BUILD_DIR)/ethernet_flow_sw_emu.xo

SW_EMU_LAYOUT_FILE := $(BUILD_DIR)/.ethernet_flow_sw_emu_layout

$(SW_EMU_LAYOUT_FILE): FORCE | $(BUILD_DIR)
	printf '%s:%s:%s:%s:%s:%s:%s:%s\n' '$(PLATFORM)' '$(FEC_MODE)' '$(MAX_FRAME)' '$(PAUSE_CLASS)' '$(RX_FILTER)' '$(RX_FILTER_GROUPS)' \
	    '$(OWN_ADDRESS_HEX_0)' '$(OWN_ADDRESS_HEX_1)' > $@.tmp
	if ! cmp -s $@.tmp $@; then mv $@.tmp $@; else rm -f $@.tmp; fi

$(BUILD_DIR)/ethernet_flow_sw_emu.xo: $(ETHERNET_FLOW_DIR)/integrations/vitis/hls/ethernet_flow_sw_emu.cpp $(ETHERNET_FLOW_DIR)/include/ethernet_flow_pipe.h $(SW_EMU_LAYOUT_FILE) | $(BUILD_DIR)
	v++ --compile --platform $(PLATFORM) --target sw_emu --save-temps --debug \
	    -DFEC=$(FEC_MODE) -DMAX_FRAME=$(MAX_FRAME) -DPAUSE_CLASS=$(PAUSE_CLASS) -DRX_FILTER=$(RX_FILTER) \
	    -DRX_FILTER_GROUPS=$(RX_FILTER_GROUPS) -DOWN_ADDRESS_0=0x$(OWN_ADDRESS_HEX_0)ull -DOWN_ADDRESS_1=0x$(OWN_ADDRESS_HEX_1)ull \
	    -I$(ETHERNET_FLOW_DIR)/include \
	    --temp_dir $(BUILD_DIR)/_x_ethernet_flow_sw_emu \
	    --kernel ethernet_flow_sw_emu --output $@ $<

# ---------------------------------------------------------------------------
# Software switch for the emulated ports
# ---------------------------------------------------------------------------

ethernet_switch: $(BUILD_DIR)/ethernet_switch

$(BUILD_DIR)/ethernet_switch: $(ETHERNET_FLOW_DIR)/tools/ethernet_switch/switch.c $(ETHERNET_FLOW_DIR)/include/ethernet_flow_pipe.h | $(BUILD_DIR)
	$(CC) -std=c11 -O2 -Wall -Wextra -Wpedantic -I$(ETHERNET_FLOW_DIR)/include -o $@ $<

# ---------------------------------------------------------------------------
# Clean
# ---------------------------------------------------------------------------

clean:
	rm -rf $(BUILD_DIR) xsim.dir *.wdb *.log *.jou *.pb *.str
