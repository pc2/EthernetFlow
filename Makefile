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

# Library source root (absolute path to this Makefile's directory)
ETHERNET_FLOW_DIR := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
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

$(BUILD_DIR)/ip_creation/cmac_usplus_0/cmac_usplus_0.xci: $(ETHERNET_FLOW_DIR)/tcl/create_cmac_ip.tcl | $(BUILD_DIR)
	mkdir -p $(BUILD_DIR)/ip_creation
	rm -rf $(BUILD_DIR)/ip_creation/cmac_usplus_0
	cd $(BUILD_DIR) && vivado -mode batch -source $< -tclargs $(PART) 0 $(CMAC_CORE_0) $(GT_GROUP_0) $(GT_REF_CLK) $(INIT_CLK) $(CMAC_VERSION)

$(BUILD_DIR)/ip_creation/cmac_usplus_1/cmac_usplus_1.xci: $(ETHERNET_FLOW_DIR)/tcl/create_cmac_ip.tcl | $(BUILD_DIR)
	mkdir -p $(BUILD_DIR)/ip_creation
	rm -rf $(BUILD_DIR)/ip_creation/cmac_usplus_1
	cd $(BUILD_DIR) && vivado -mode batch -source $< -tclargs $(PART) 1 $(CMAC_CORE_1) $(GT_GROUP_1) $(GT_REF_CLK) $(INIT_CLK) $(CMAC_VERSION)

# ---------------------------------------------------------------------------
# Verilog templating and define generation
# ---------------------------------------------------------------------------

$(BUILD_DIR)/rtl/ethernet_flow_0.v: $(ETHERNET_FLOW_DIR)/rtl/ethernet_flow.v.template.v
	mkdir -p $(BUILD_DIR)/rtl
	cp $< $@
	sed -i 's/@@@instance@@@/0/g' $@

$(BUILD_DIR)/rtl/ethernet_flow_1.v: $(ETHERNET_FLOW_DIR)/rtl/ethernet_flow.v.template.v
	mkdir -p $(BUILD_DIR)/rtl
	cp $< $@
	sed -i 's/@@@instance@@@/1/g' $@

$(BUILD_DIR)/rtl/hw_emu/ethernet_flow_0.v: $(ETHERNET_FLOW_DIR)/rtl/ethernet_flow.v.template.v
	mkdir -p $(BUILD_DIR)/rtl/hw_emu
	cp $< $@
	sed -i 's/@@@instance@@@/0/g' $@

$(BUILD_DIR)/rtl/hw_emu/ethernet_flow_1.v: $(ETHERNET_FLOW_DIR)/rtl/ethernet_flow.v.template.v
	mkdir -p $(BUILD_DIR)/rtl/hw_emu
	cp $< $@
	sed -i 's/@@@instance@@@/1/g' $@

# The define file follows the variables on the command line, not only the Makefile.
SETTINGS := $(RX_FIFO_DEPTH):$(RX_FIFO_PROG_FULL):$(RX_FIFO_PROG_EMPTY):$(TX_FIFO_DEPTH):$(FEC_MODE):$(MAX_FRAME):$(PAUSE_QUANTA):$(PAUSE_REFRESH):$(PAUSE_CLASS):$(RX_FILTER):$(RX_FILTER_GROUPS)
SETTINGS_FILE := $(BUILD_DIR)/rtl/.settings

.PHONY: FORCE
FORCE:

$(SETTINGS_FILE): FORCE
	mkdir -p $(BUILD_DIR)/rtl
	printf '%s\n' '$(SETTINGS)' > $@.tmp
	if ! cmp -s $@.tmp $@; then mv $@.tmp $@; else rm -f $@.tmp; fi

# VPL compiles linked RTL kernels in a shared Verilog macro scope. Clear every
# setting first so another packaged kernel cannot select our layout.
$(BUILD_DIR)/rtl/ethernet_flow_define.v: $(ETHERNET_FLOW_DIR)/Makefile $(SETTINGS_FILE)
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
		"\`define ETHERNET_FLOW_RX_FILTER_GROUPS $(RX_FILTER_GROUPS)" > $@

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

$(BUILD_DIR)/ethernet_flow_hw_0.xo: $(RTL_HW_SRC_0) $(ETHERNET_FLOW_DIR)/tcl/pack_kernel.tcl
	rm -rf $(BUILD_DIR)/ethernet_flow_hw_0_project
	mkdir -p $(BUILD_DIR)/ethernet_flow_hw_0_project
	cd $(BUILD_DIR)/ethernet_flow_hw_0_project && vivado -mode batch \
		-source $(ETHERNET_FLOW_DIR)/tcl/pack_kernel.tcl \
		-tclargs hw $(PART) 0 $(ETHERNET_FLOW_DIR) $(BUILD_DIR) $(BOARD)

$(BUILD_DIR)/ethernet_flow_hw_1.xo: $(RTL_HW_SRC_1) $(ETHERNET_FLOW_DIR)/tcl/pack_kernel.tcl
	rm -rf $(BUILD_DIR)/ethernet_flow_hw_1_project
	mkdir -p $(BUILD_DIR)/ethernet_flow_hw_1_project
	cd $(BUILD_DIR)/ethernet_flow_hw_1_project && vivado -mode batch \
		-source $(ETHERNET_FLOW_DIR)/tcl/pack_kernel.tcl \
		-tclargs hw $(PART) 1 $(ETHERNET_FLOW_DIR) $(BUILD_DIR) $(BOARD)

# ---------------------------------------------------------------------------
# Kernel packaging (hw_emu)
# ---------------------------------------------------------------------------

ethernet_hw_emu: $(BUILD_DIR)/ethernet_flow_hw_emu_0.xo $(BUILD_DIR)/ethernet_flow_hw_emu_1.xo

$(BUILD_DIR)/ethernet_flow_hw_emu_0.xo: $(RTL_HW_EMU_SRC_0) $(ETHERNET_FLOW_DIR)/tcl/pack_kernel.tcl
	rm -rf $(BUILD_DIR)/ethernet_flow_hw_emu_0_project
	mkdir -p $(BUILD_DIR)/ethernet_flow_hw_emu_0_project
	cd $(BUILD_DIR)/ethernet_flow_hw_emu_0_project && vivado -mode batch \
		-source $(ETHERNET_FLOW_DIR)/tcl/pack_kernel.tcl \
		-tclargs hw_emu $(PART) 0 $(ETHERNET_FLOW_DIR) $(BUILD_DIR) $(BOARD)

$(BUILD_DIR)/ethernet_flow_hw_emu_1.xo: $(RTL_HW_EMU_SRC_1) $(ETHERNET_FLOW_DIR)/tcl/pack_kernel.tcl
	rm -rf $(BUILD_DIR)/ethernet_flow_hw_emu_1_project
	mkdir -p $(BUILD_DIR)/ethernet_flow_hw_emu_1_project
	cd $(BUILD_DIR)/ethernet_flow_hw_emu_1_project && vivado -mode batch \
		-source $(ETHERNET_FLOW_DIR)/tcl/pack_kernel.tcl \
		-tclargs hw_emu $(PART) 1 $(ETHERNET_FLOW_DIR) $(BUILD_DIR) $(BOARD)

# ---------------------------------------------------------------------------
# HLS kernel packaging (sw_emu)
# ---------------------------------------------------------------------------

ethernet_sw_emu: $(BUILD_DIR)/ethernet_flow_sw_emu.xo

SW_EMU_LAYOUT_FILE := $(BUILD_DIR)/.ethernet_flow_sw_emu_layout

$(SW_EMU_LAYOUT_FILE): FORCE | $(BUILD_DIR)
	printf '%s:%s:%s:%s:%s:%s\n' '$(PLATFORM)' '$(FEC_MODE)' '$(MAX_FRAME)' '$(PAUSE_CLASS)' '$(RX_FILTER)' '$(RX_FILTER_GROUPS)' > $@.tmp
	if ! cmp -s $@.tmp $@; then mv $@.tmp $@; else rm -f $@.tmp; fi

$(BUILD_DIR)/ethernet_flow_sw_emu.xo: $(ETHERNET_FLOW_DIR)/hls/ethernet_flow_sw_emu.cpp $(ETHERNET_FLOW_DIR)/include/ethernet_flow_pipe.h $(SW_EMU_LAYOUT_FILE) | $(BUILD_DIR)
	v++ --compile --platform $(PLATFORM) --target sw_emu --save-temps --debug \
	    -DFEC=$(FEC_MODE) -DMAX_FRAME=$(MAX_FRAME) -DPAUSE_CLASS=$(PAUSE_CLASS) -DRX_FILTER=$(RX_FILTER) \
	    -DRX_FILTER_GROUPS=$(RX_FILTER_GROUPS) -I$(ETHERNET_FLOW_DIR)/include \
	    --temp_dir $(BUILD_DIR)/_x_ethernet_flow_sw_emu \
	    --kernel ethernet_flow_sw_emu --output $@ $<

# ---------------------------------------------------------------------------
# Software switch for the emulated ports
# ---------------------------------------------------------------------------

ethernet_switch: $(BUILD_DIR)/ethernet_switch

$(BUILD_DIR)/ethernet_switch: $(ETHERNET_FLOW_DIR)/tools/ethernet_switch/switch.c $(ETHERNET_FLOW_DIR)/include/ethernet_flow_pipe.h | $(BUILD_DIR)
	$(CC) -std=c11 -O2 -Wall -Wextra -Wpedantic -I$(ETHERNET_FLOW_DIR)/include -o $@ $<

# ---------------------------------------------------------------------------
# Verilog testbenches (run from CWD, use xsim.dir locally)
# ---------------------------------------------------------------------------

XPM_CDC := $(XILINX_VIVADO)/data/ip/xpm/xpm_cdc/hdl/xpm_cdc.sv
GLBL := $(XILINX_VIVADO)/data/verilog/src/glbl.v
STREAM_TEST_WIDTH ?= 512

.PHONY: control_s_axi_tb run_control_s_axi_tb run_control_s_axi_tb_gui

xsim.dir/work/ethernet_flow_control_s_axi.sdb: $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_control_s_axi.v $(BUILD_DIR)/rtl/ethernet_flow_define.v
	xvlog $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_control_s_axi.v -i $(BUILD_DIR)/rtl

xsim.dir/work/ethernet_flow_control_s_axi_tb.sdb: $(ETHERNET_FLOW_DIR)/rtl/tb/ethernet_flow_control_s_axi_tb.v $(BUILD_DIR)/rtl/ethernet_flow_define.v
	xvlog $< -i $(BUILD_DIR)/rtl

xsim.dir/control_s_axi_tb/xsimk: xsim.dir/work/ethernet_flow_control_s_axi.sdb xsim.dir/work/ethernet_flow_control_s_axi_tb.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical ethernet_flow_control_s_axi_tb -s control_s_axi_tb

control_s_axi_tb: xsim.dir/control_s_axi_tb/xsimk

run_control_s_axi_tb: control_s_axi_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tcl/run_control_s_axi_tb.tcl control_s_axi_tb --wdb control_s_axi_tb.wdb

run_control_s_axi_tb_gui: control_s_axi_tb
	xsim --gui control_s_axi_tb

.PHONY: padding_tb run_padding_tb run_padding_tb_gui

xsim.dir/work/ethernet_flow_padding.sdb: $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_padding.v
	xvlog $<

xsim.dir/work/ethernet_flow_padding_tb.sdb: $(ETHERNET_FLOW_DIR)/rtl/tb/ethernet_flow_padding_tb.v
	xvlog $<

xsim.dir/padding_tb_$(STREAM_TEST_WIDTH)/xsimk: xsim.dir/work/ethernet_flow_padding.sdb xsim.dir/work/ethernet_flow_padding_tb.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical -generic_top DATA_WIDTH=$(STREAM_TEST_WIDTH) ethernet_flow_padding_tb -s padding_tb_$(STREAM_TEST_WIDTH)

padding_tb: xsim.dir/padding_tb_$(STREAM_TEST_WIDTH)/xsimk

run_padding_tb: padding_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tcl/run_padding_tb.tcl padding_tb_$(STREAM_TEST_WIDTH) --wdb padding_tb_$(STREAM_TEST_WIDTH).wdb

run_padding_tb_gui: padding_tb
	xsim --gui padding_tb_$(STREAM_TEST_WIDTH)

.PHONY: pause_tb run_pause_tb run_pause_tb_gui

xsim.dir/work/ethernet_flow_pause.sdb: $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_pause.v
	xvlog $<

xsim.dir/work/ethernet_flow_pause_tb.sdb: $(ETHERNET_FLOW_DIR)/rtl/tb/ethernet_flow_pause_tb.v
	xvlog $<

xsim.dir/pause_tb/xsimk: xsim.dir/work/ethernet_flow_pause.sdb xsim.dir/work/ethernet_flow_pause_tb.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical ethernet_flow_pause_tb -s pause_tb

pause_tb: xsim.dir/pause_tb/xsimk

run_pause_tb: pause_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tcl/run_pause_tb.tcl pause_tb --wdb pause_tb.wdb

run_pause_tb_gui: pause_tb
	xsim --gui pause_tb

.PHONY: filter_tb run_filter_tb run_filter_tb_gui

xsim.dir/work/ethernet_flow_filter.sdb: $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_filter.v
	xvlog $<

xsim.dir/work/ethernet_flow_filter_tb.sdb: $(ETHERNET_FLOW_DIR)/rtl/tb/ethernet_flow_filter_tb.v
	xvlog $<

xsim.dir/filter_tb_$(STREAM_TEST_WIDTH)/xsimk: xsim.dir/work/ethernet_flow_filter.sdb xsim.dir/work/ethernet_flow_filter_tb.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical -generic_top DATA_WIDTH=$(STREAM_TEST_WIDTH) ethernet_flow_filter_tb -s filter_tb_$(STREAM_TEST_WIDTH)

filter_tb: xsim.dir/filter_tb_$(STREAM_TEST_WIDTH)/xsimk

run_filter_tb: filter_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tcl/run_filter_tb.tcl filter_tb_$(STREAM_TEST_WIDTH) --wdb filter_tb_$(STREAM_TEST_WIDTH).wdb

run_filter_tb_gui: filter_tb
	xsim --gui filter_tb_$(STREAM_TEST_WIDTH)

.PHONY: tx_guard_tb run_tx_guard_tb run_tx_guard_tb_gui

xsim.dir/work/ethernet_flow_tx_guard.sdb: $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_tx_guard.v
	xvlog $<

xsim.dir/work/ethernet_flow_tx_guard_tb.sdb: $(ETHERNET_FLOW_DIR)/rtl/tb/ethernet_flow_tx_guard_tb.v
	xvlog $<

xsim.dir/tx_guard_tb_$(STREAM_TEST_WIDTH)/xsimk: xsim.dir/work/ethernet_flow_tx_guard.sdb xsim.dir/work/ethernet_flow_tx_guard_tb.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical -generic_top DATA_WIDTH=$(STREAM_TEST_WIDTH) ethernet_flow_tx_guard_tb -s tx_guard_tb_$(STREAM_TEST_WIDTH)

tx_guard_tb: xsim.dir/tx_guard_tb_$(STREAM_TEST_WIDTH)/xsimk

run_tx_guard_tb: tx_guard_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tcl/run_tx_guard_tb.tcl tx_guard_tb_$(STREAM_TEST_WIDTH) --wdb tx_guard_tb_$(STREAM_TEST_WIDTH).wdb

run_tx_guard_tb_gui: tx_guard_tb
	xsim --gui tx_guard_tb_$(STREAM_TEST_WIDTH)

.PHONY: register_slice_tb run_register_slice_tb run_register_slice_tb_gui

xsim.dir/work/ethernet_flow_register_slice.sdb: $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_register_slice.v
	xvlog $<

xsim.dir/work/ethernet_flow_register_slice_tb.sdb: $(ETHERNET_FLOW_DIR)/rtl/tb/ethernet_flow_register_slice_tb.v
	xvlog $<

xsim.dir/register_slice_tb/xsimk: xsim.dir/work/ethernet_flow_register_slice.sdb xsim.dir/work/ethernet_flow_register_slice_tb.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical ethernet_flow_register_slice_tb -s register_slice_tb

register_slice_tb: xsim.dir/register_slice_tb/xsimk

run_register_slice_tb: register_slice_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tcl/run_register_slice_tb.tcl register_slice_tb --wdb register_slice_tb.wdb

run_register_slice_tb_gui: register_slice_tb
	xsim --gui register_slice_tb

.PHONY: link_tb run_link_tb run_link_tb_gui

xsim.dir/work/xpm_cdc_single.sdb: $(XPM_CDC)
	xvlog -sv $<

xsim.dir/work/glbl.sdb: $(GLBL)
	xvlog $<

xsim.dir/work/ethernet_flow_link.sdb: $(ETHERNET_FLOW_DIR)/rtl/mac/cmac_usplus/ethernet_flow_link.v
	xvlog $<

xsim.dir/work/ethernet_flow_link_tb.sdb: $(ETHERNET_FLOW_DIR)/rtl/tb/ethernet_flow_link_tb.v
	xvlog $<

xsim.dir/link_tb/xsimk: xsim.dir/work/xpm_cdc_single.sdb xsim.dir/work/glbl.sdb xsim.dir/work/ethernet_flow_link.sdb xsim.dir/work/ethernet_flow_link_tb.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical ethernet_flow_link_tb glbl -s link_tb

link_tb: xsim.dir/link_tb/xsimk

run_link_tb: link_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tcl/run_link_tb.tcl link_tb --wdb link_tb.wdb

run_link_tb_gui: link_tb
	xsim --gui link_tb

# The DRP bridge against the simulation model of the CMAC hard block from the unisim and secureip libraries.
.PHONY: drp_tb run_drp_tb run_drp_tb_gui

xsim.dir/work/ethernet_flow_drp.sdb: $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_drp.v
	xvlog $<

xsim.dir/work/ethernet_flow_drp_tb.sdb: $(ETHERNET_FLOW_DIR)/rtl/tb/ethernet_flow_drp_tb.v
	xvlog $<

xsim.dir/drp_tb/xsimk: xsim.dir/work/xpm_cdc_single.sdb xsim.dir/work/glbl.sdb xsim.dir/work/ethernet_flow_drp.sdb xsim.dir/work/ethernet_flow_drp_tb.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical -L unisims_ver -L secureip ethernet_flow_drp_tb glbl -s drp_tb

drp_tb: xsim.dir/drp_tb/xsimk

run_drp_tb: drp_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tcl/run_drp_tb.tcl drp_tb --wdb drp_tb.wdb

run_drp_tb_gui: drp_tb
	xsim --gui drp_tb

# The hw_emu kernel top with the DPI-C MAC stub, the pipes are prepared as a loopback.
.PHONY: hw_emu_tb run_hw_emu_tb run_hw_emu_tb_gui

XPM_FIFO := $(XILINX_VIVADO)/data/ip/xpm/xpm_fifo/hdl/xpm_fifo.sv
XPM_MEMORY := $(XILINX_VIVADO)/data/ip/xpm/xpm_memory/hdl/xpm_memory.sv
HW_EMU_TB_PIPE_DIR := $(BUILD_DIR)/hw_emu_tb

xsim.dir/work/xpm_memory_base.sdb: $(XPM_MEMORY)
	xvlog -sv $<

xsim.dir/work/xpm_fifo_axis.sdb: $(XPM_FIFO)
	xvlog -sv $<

.PHONY: dcmac_tb run_dcmac_tb dcmac_io_tb run_dcmac_io_tb dcmac_port_tb run_dcmac_port_tb

.PHONY: dcmac_pause_tb run_dcmac_pause_tb

xsim.dir/work/ethernet_flow_dcmac_pause.sdb: $(ETHERNET_FLOW_DIR)/rtl/mac/dcmac/ethernet_flow_dcmac_pause.sv
	xvlog -sv $<

xsim.dir/work/ethernet_flow_dcmac_pause_bd.sdb: $(ETHERNET_FLOW_DIR)/rtl/mac/dcmac/ethernet_flow_dcmac_pause_bd.v
	xvlog $<

xsim.dir/work/ethernet_flow_dcmac_pause_tb.sdb: $(ETHERNET_FLOW_DIR)/rtl/tb/ethernet_flow_dcmac_pause_tb.sv
	xvlog -sv $<

xsim.dir/dcmac_pause_tb/xsimk: xsim.dir/work/ethernet_flow_dcmac_pause.sdb xsim.dir/work/ethernet_flow_dcmac_pause_bd.sdb xsim.dir/work/ethernet_flow_dcmac_pause_tb.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical ethernet_flow_dcmac_pause_tb -s dcmac_pause_tb

dcmac_pause_tb: xsim.dir/dcmac_pause_tb/xsimk

run_dcmac_pause_tb: dcmac_pause_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tcl/run_dcmac_pause_tb.tcl dcmac_pause_tb --wdb dcmac_pause_tb.wdb

xsim.dir/work/ethernet_flow_dcmac_port.sdb: $(ETHERNET_FLOW_DIR)/rtl/mac/dcmac/ethernet_flow_dcmac_port.sv $(BUILD_DIR)/rtl/ethernet_flow_define.v
	xvlog -sv $< -i $(BUILD_DIR)/rtl

xsim.dir/work/ethernet_flow_dcmac_port_bd.sdb: $(ETHERNET_FLOW_DIR)/rtl/mac/dcmac/ethernet_flow_dcmac_port_bd.v $(BUILD_DIR)/rtl/ethernet_flow_define.v
	xvlog $< -i $(BUILD_DIR)/rtl

xsim.dir/work/ethernet_flow_dcmac_monitor.sdb: $(ETHERNET_FLOW_DIR)/rtl/mac/dcmac/ethernet_flow_dcmac_monitor.sv
	xvlog -sv $<

xsim.dir/work/ethernet_flow_application_monitor.sdb: $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_application_monitor.v
	xvlog $<

xsim.dir/work/ethernet_flow_sync_bus.sdb: $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_sync_bus.v
	xvlog $<

xsim.dir/work/ethernet_flow_dcmac_port_tb.sdb: $(ETHERNET_FLOW_DIR)/rtl/tb/ethernet_flow_dcmac_port_tb.sv
	xvlog -sv $<

xsim.dir/dcmac_port_tb/xsimk: xsim.dir/work/ethernet_flow_dcmac_port.sdb xsim.dir/work/ethernet_flow_dcmac_port_bd.sdb xsim.dir/work/ethernet_flow_dcmac_monitor.sdb xsim.dir/work/ethernet_flow_application_monitor.sdb xsim.dir/work/ethernet_flow_dcmac_port_tb.sdb xsim.dir/work/ethernet_flow_dcmac_rx.sdb xsim.dir/work/ethernet_flow_dcmac_tx.sdb xsim.dir/work/ethernet_flow_control_s_axi.sdb xsim.dir/work/ethernet_flow_sync_bus.sdb xsim.dir/work/ethernet_flow_register_slice.sdb xsim.dir/work/ethernet_flow_padding.sdb xsim.dir/work/ethernet_flow_tx_guard.sdb xsim.dir/work/ethernet_flow_io.sdb xsim.dir/work/ethernet_flow_filter.sdb xsim.dir/work/ethernet_flow_pause.sdb xsim.dir/work/xpm_cdc_single.sdb xsim.dir/work/xpm_memory_base.sdb xsim.dir/work/xpm_fifo_axis.sdb xsim.dir/work/glbl.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical ethernet_flow_dcmac_port_tb glbl -s dcmac_port_tb

dcmac_port_tb: xsim.dir/dcmac_port_tb/xsimk

run_dcmac_port_tb: dcmac_port_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tcl/run_dcmac_port_tb.tcl dcmac_port_tb --wdb dcmac_port_tb.wdb

xsim.dir/work/ethernet_flow_dcmac_rx.sdb: $(ETHERNET_FLOW_DIR)/rtl/mac/dcmac/ethernet_flow_dcmac_rx.sv
	xvlog -sv $<

xsim.dir/work/ethernet_flow_dcmac_tx.sdb: $(ETHERNET_FLOW_DIR)/rtl/mac/dcmac/ethernet_flow_dcmac_tx.sv
	xvlog -sv $<

xsim.dir/work/ethernet_flow_dcmac_tb.sdb: $(ETHERNET_FLOW_DIR)/rtl/tb/ethernet_flow_dcmac_tb.sv
	xvlog -sv $<

xsim.dir/dcmac_tb/xsimk: xsim.dir/work/ethernet_flow_dcmac_rx.sdb xsim.dir/work/ethernet_flow_dcmac_tx.sdb xsim.dir/work/ethernet_flow_dcmac_tb.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical ethernet_flow_dcmac_tb -s dcmac_tb

dcmac_tb: xsim.dir/dcmac_tb/xsimk

run_dcmac_tb: dcmac_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tcl/run_dcmac_tb.tcl dcmac_tb --wdb dcmac_tb.wdb

.PHONY: io_tb run_io_tb

xsim.dir/work/ethernet_flow_io.sdb: $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_io.v $(BUILD_DIR)/rtl/ethernet_flow_define.v
	xvlog $< -i $(BUILD_DIR)/rtl

xsim.dir/work/ethernet_flow_io_tb.sdb: $(ETHERNET_FLOW_DIR)/rtl/tb/ethernet_flow_io_tb.sv $(BUILD_DIR)/rtl/ethernet_flow_define.v
	xvlog -sv $< -i $(BUILD_DIR)/rtl

xsim.dir/io_tb_$(STREAM_TEST_WIDTH)/xsimk: xsim.dir/work/ethernet_flow_io.sdb xsim.dir/work/ethernet_flow_io_tb.sdb xsim.dir/work/ethernet_flow_filter.sdb xsim.dir/work/xpm_cdc_single.sdb xsim.dir/work/xpm_memory_base.sdb xsim.dir/work/xpm_fifo_axis.sdb xsim.dir/work/glbl.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical -generic_top DATA_WIDTH=$(STREAM_TEST_WIDTH) ethernet_flow_io_tb glbl -s io_tb_$(STREAM_TEST_WIDTH)

io_tb: xsim.dir/io_tb_$(STREAM_TEST_WIDTH)/xsimk

run_io_tb: io_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tcl/run_io_tb.tcl io_tb_$(STREAM_TEST_WIDTH) --wdb io_tb_$(STREAM_TEST_WIDTH).wdb

xsim.dir/dcmac_io_tb/xsimk: xsim.dir/work/ethernet_flow_io.sdb xsim.dir/work/ethernet_flow_io_tb.sdb xsim.dir/work/ethernet_flow_filter.sdb xsim.dir/work/ethernet_flow_dcmac_rx.sdb xsim.dir/work/ethernet_flow_dcmac_tx.sdb xsim.dir/work/xpm_cdc_single.sdb xsim.dir/work/xpm_memory_base.sdb xsim.dir/work/xpm_fifo_axis.sdb xsim.dir/work/glbl.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical -generic_top DATA_WIDTH=1024 -generic_top DCMAC_LOOPBACK=1 ethernet_flow_io_tb glbl -s dcmac_io_tb

dcmac_io_tb: xsim.dir/dcmac_io_tb/xsimk

run_dcmac_io_tb: dcmac_io_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tcl/run_io_tb.tcl dcmac_io_tb --wdb dcmac_io_tb.wdb

xsim.dir/work/ethernet_flow_0.sdb: $(RTL_HW_EMU_SRC_0)
	xvlog $(filter %.v,$(filter-out %_define.v,$(RTL_HW_EMU_SRC_0))) -i $(BUILD_DIR)/rtl/hw_emu
	xvlog -sv $(filter %.sv,$(RTL_HW_EMU_SRC_0)) -i $(BUILD_DIR)/rtl/hw_emu

xsim.dir/work/ethernet_flow_hw_emu_tb.sdb: $(ETHERNET_FLOW_DIR)/rtl/tb/ethernet_flow_hw_emu_tb.sv $(BUILD_DIR)/rtl/hw_emu/ethernet_flow_define.v
	xvlog -sv $< -i $(BUILD_DIR)/rtl/hw_emu

xsim.dir/work/xsc/dpi.so: $(ETHERNET_FLOW_DIR)/rtl/mac/stub/ethernet_flow_dpi.c $(ETHERNET_FLOW_DIR)/include/ethernet_flow_pipe.h
	xsc $<

xsim.dir/hw_emu_tb/xsimk: xsim.dir/work/xpm_cdc_single.sdb xsim.dir/work/xpm_memory_base.sdb xsim.dir/work/xpm_fifo_axis.sdb xsim.dir/work/glbl.sdb xsim.dir/work/ethernet_flow_0.sdb xsim.dir/work/ethernet_flow_hw_emu_tb.sdb xsim.dir/work/xsc/dpi.so
	xelab -mt 4 -timescale 1ns/1ps -debug typical -sv_lib dpi ethernet_flow_hw_emu_tb glbl -s hw_emu_tb

hw_emu_tb: xsim.dir/hw_emu_tb/xsimk

run_hw_emu_tb: hw_emu_tb
	rm -rf $(HW_EMU_TB_PIPE_DIR)
	$(ETHERNET_FLOW_DIR)/tools/topomux loopback 1 --links-per-fpga 1 --backend emulation --base-dir $(HW_EMU_TB_PIPE_DIR) | bash -e
	ETHERNET_FLOW_PIPE_DIR=$(HW_EMU_TB_PIPE_DIR) ETHERNET_FLOW_RANK=0 xsim --tclbatch $(ETHERNET_FLOW_DIR)/tcl/run_hw_emu_tb.tcl hw_emu_tb --wdb hw_emu_tb.wdb

run_hw_emu_tb_gui: hw_emu_tb
	rm -rf $(HW_EMU_TB_PIPE_DIR)
	$(ETHERNET_FLOW_DIR)/tools/topomux loopback 1 --links-per-fpga 1 --backend emulation --base-dir $(HW_EMU_TB_PIPE_DIR) | bash -e
	ETHERNET_FLOW_PIPE_DIR=$(HW_EMU_TB_PIPE_DIR) ETHERNET_FLOW_RANK=0 xsim --gui hw_emu_tb

# ---------------------------------------------------------------------------
# Clean
# ---------------------------------------------------------------------------

clean:
	rm -rf $(BUILD_DIR) xsim.dir *.wdb *.log *.jou *.pb *.str
