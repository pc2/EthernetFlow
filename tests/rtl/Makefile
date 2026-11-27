# ---------------------------------------------------------------------------
# Verilog testbenches (run from CWD, use xsim.dir locally)
# ---------------------------------------------------------------------------

XPM_CDC := $(XILINX_VIVADO)/data/ip/xpm/xpm_cdc/hdl/xpm_cdc.sv
GLBL := $(XILINX_VIVADO)/data/verilog/src/glbl.v
STREAM_TEST_WIDTH ?= 512

.PHONY: control_s_axi_tb run_control_s_axi_tb run_control_s_axi_tb_gui

xsim.dir/work/ethernet_flow_control_s_axi.sdb: $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_control_s_axi.v $(BUILD_DIR)/rtl/ethernet_flow_define.v
	xvlog $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_control_s_axi.v -i $(BUILD_DIR)/rtl

xsim.dir/work/ethernet_flow_control_s_axi_tb.sdb: $(ETHERNET_FLOW_DIR)/tests/rtl/ethernet_flow_control_s_axi_tb.v $(BUILD_DIR)/rtl/ethernet_flow_define.v
	xvlog $< -i $(BUILD_DIR)/rtl

xsim.dir/control_s_axi_tb/xsimk: xsim.dir/work/ethernet_flow_control_s_axi.sdb xsim.dir/work/ethernet_flow_control_s_axi_tb.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical ethernet_flow_control_s_axi_tb -s control_s_axi_tb

control_s_axi_tb: xsim.dir/control_s_axi_tb/xsimk

run_control_s_axi_tb: control_s_axi_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tests/rtl/tcl/run_control_s_axi_tb.tcl control_s_axi_tb --wdb control_s_axi_tb.wdb

run_control_s_axi_tb_gui: control_s_axi_tb
	xsim --gui control_s_axi_tb

.PHONY: padding_tb run_padding_tb run_padding_tb_gui

xsim.dir/work/ethernet_flow_padding.sdb: $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_padding.v
	xvlog $<

xsim.dir/work/ethernet_flow_padding_tb.sdb: $(ETHERNET_FLOW_DIR)/tests/rtl/ethernet_flow_padding_tb.v
	xvlog $<

xsim.dir/padding_tb_$(STREAM_TEST_WIDTH)/xsimk: xsim.dir/work/ethernet_flow_padding.sdb xsim.dir/work/ethernet_flow_padding_tb.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical -generic_top DATA_WIDTH=$(STREAM_TEST_WIDTH) ethernet_flow_padding_tb -s padding_tb_$(STREAM_TEST_WIDTH)

padding_tb: xsim.dir/padding_tb_$(STREAM_TEST_WIDTH)/xsimk

run_padding_tb: padding_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tests/rtl/tcl/run_padding_tb.tcl padding_tb_$(STREAM_TEST_WIDTH) --wdb padding_tb_$(STREAM_TEST_WIDTH).wdb

run_padding_tb_gui: padding_tb
	xsim --gui padding_tb_$(STREAM_TEST_WIDTH)

.PHONY: pause_tb run_pause_tb run_pause_tb_gui

xsim.dir/work/ethernet_flow_pause.sdb: $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_pause.v
	xvlog $<

xsim.dir/work/ethernet_flow_pause_tb.sdb: $(ETHERNET_FLOW_DIR)/tests/rtl/ethernet_flow_pause_tb.v
	xvlog $<

xsim.dir/pause_tb/xsimk: xsim.dir/work/ethernet_flow_pause.sdb xsim.dir/work/ethernet_flow_pause_tb.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical ethernet_flow_pause_tb -s pause_tb

pause_tb: xsim.dir/pause_tb/xsimk

run_pause_tb: pause_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tests/rtl/tcl/run_pause_tb.tcl pause_tb --wdb pause_tb.wdb

run_pause_tb_gui: pause_tb
	xsim --gui pause_tb

.PHONY: filter_tb run_filter_tb run_filter_tb_gui

xsim.dir/work/ethernet_flow_filter.sdb: $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_filter.v
	xvlog $<

xsim.dir/work/ethernet_flow_filter_tb.sdb: $(ETHERNET_FLOW_DIR)/tests/rtl/ethernet_flow_filter_tb.v
	xvlog $<

xsim.dir/filter_tb_$(STREAM_TEST_WIDTH)/xsimk: xsim.dir/work/ethernet_flow_filter.sdb xsim.dir/work/ethernet_flow_filter_tb.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical -generic_top DATA_WIDTH=$(STREAM_TEST_WIDTH) ethernet_flow_filter_tb -s filter_tb_$(STREAM_TEST_WIDTH)

filter_tb: xsim.dir/filter_tb_$(STREAM_TEST_WIDTH)/xsimk

run_filter_tb: filter_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tests/rtl/tcl/run_filter_tb.tcl filter_tb_$(STREAM_TEST_WIDTH) --wdb filter_tb_$(STREAM_TEST_WIDTH).wdb

run_filter_tb_gui: filter_tb
	xsim --gui filter_tb_$(STREAM_TEST_WIDTH)

.PHONY: tx_guard_tb run_tx_guard_tb run_tx_guard_tb_gui

xsim.dir/work/ethernet_flow_tx_guard.sdb: $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_tx_guard.v
	xvlog $<

xsim.dir/work/ethernet_flow_tx_guard_tb.sdb: $(ETHERNET_FLOW_DIR)/tests/rtl/ethernet_flow_tx_guard_tb.v
	xvlog $<

xsim.dir/tx_guard_tb_$(STREAM_TEST_WIDTH)/xsimk: xsim.dir/work/ethernet_flow_tx_guard.sdb xsim.dir/work/ethernet_flow_tx_guard_tb.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical -generic_top DATA_WIDTH=$(STREAM_TEST_WIDTH) ethernet_flow_tx_guard_tb -s tx_guard_tb_$(STREAM_TEST_WIDTH)

tx_guard_tb: xsim.dir/tx_guard_tb_$(STREAM_TEST_WIDTH)/xsimk

run_tx_guard_tb: tx_guard_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tests/rtl/tcl/run_tx_guard_tb.tcl tx_guard_tb_$(STREAM_TEST_WIDTH) --wdb tx_guard_tb_$(STREAM_TEST_WIDTH).wdb

run_tx_guard_tb_gui: tx_guard_tb
	xsim --gui tx_guard_tb_$(STREAM_TEST_WIDTH)

.PHONY: register_slice_tb run_register_slice_tb run_register_slice_tb_gui

xsim.dir/work/ethernet_flow_register_slice.sdb: $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_register_slice.v
	xvlog $<

xsim.dir/work/ethernet_flow_register_slice_tb.sdb: $(ETHERNET_FLOW_DIR)/tests/rtl/ethernet_flow_register_slice_tb.v
	xvlog $<

xsim.dir/register_slice_tb/xsimk: xsim.dir/work/ethernet_flow_register_slice.sdb xsim.dir/work/ethernet_flow_register_slice_tb.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical ethernet_flow_register_slice_tb -s register_slice_tb

register_slice_tb: xsim.dir/register_slice_tb/xsimk

run_register_slice_tb: register_slice_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tests/rtl/tcl/run_register_slice_tb.tcl register_slice_tb --wdb register_slice_tb.wdb

run_register_slice_tb_gui: register_slice_tb
	xsim --gui register_slice_tb

.PHONY: link_tb run_link_tb run_link_tb_gui

xsim.dir/work/xpm_cdc_single.sdb: $(XPM_CDC)
	xvlog -sv $<

xsim.dir/work/glbl.sdb: $(GLBL)
	xvlog $<

xsim.dir/work/ethernet_flow_link.sdb: $(ETHERNET_FLOW_DIR)/rtl/mac/cmac_usplus/ethernet_flow_link.v
	xvlog $<

xsim.dir/work/ethernet_flow_link_tb.sdb: $(ETHERNET_FLOW_DIR)/tests/rtl/ethernet_flow_link_tb.v
	xvlog $<

xsim.dir/link_tb/xsimk: xsim.dir/work/xpm_cdc_single.sdb xsim.dir/work/glbl.sdb xsim.dir/work/ethernet_flow_link.sdb xsim.dir/work/ethernet_flow_link_tb.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical ethernet_flow_link_tb glbl -s link_tb

link_tb: xsim.dir/link_tb/xsimk

run_link_tb: link_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tests/rtl/tcl/run_link_tb.tcl link_tb --wdb link_tb.wdb

run_link_tb_gui: link_tb
	xsim --gui link_tb

# The DRP bridge against the simulation model of the CMAC hard block from the unisim and secureip libraries.
.PHONY: drp_tb run_drp_tb run_drp_tb_gui

xsim.dir/work/ethernet_flow_drp.sdb: $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_drp.v
	xvlog $<

xsim.dir/work/ethernet_flow_drp_tb.sdb: $(ETHERNET_FLOW_DIR)/tests/rtl/ethernet_flow_drp_tb.v
	xvlog $<

xsim.dir/drp_tb/xsimk: xsim.dir/work/xpm_cdc_single.sdb xsim.dir/work/glbl.sdb xsim.dir/work/ethernet_flow_drp.sdb xsim.dir/work/ethernet_flow_drp_tb.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical -L unisims_ver -L secureip ethernet_flow_drp_tb glbl -s drp_tb

drp_tb: xsim.dir/drp_tb/xsimk

run_drp_tb: drp_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tests/rtl/tcl/run_drp_tb.tcl drp_tb --wdb drp_tb.wdb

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

xsim.dir/work/ethernet_flow_dcmac_pause_tb.sdb: $(ETHERNET_FLOW_DIR)/tests/rtl/ethernet_flow_dcmac_pause_tb.sv
	xvlog -sv $<

xsim.dir/dcmac_pause_tb/xsimk: xsim.dir/work/ethernet_flow_dcmac_pause.sdb xsim.dir/work/ethernet_flow_dcmac_pause_bd.sdb xsim.dir/work/ethernet_flow_dcmac_pause_tb.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical ethernet_flow_dcmac_pause_tb -s dcmac_pause_tb

dcmac_pause_tb: xsim.dir/dcmac_pause_tb/xsimk

run_dcmac_pause_tb: dcmac_pause_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tests/rtl/tcl/run_dcmac_pause_tb.tcl dcmac_pause_tb --wdb dcmac_pause_tb.wdb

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

xsim.dir/work/ethernet_flow_dcmac_port_tb.sdb: $(ETHERNET_FLOW_DIR)/tests/rtl/ethernet_flow_dcmac_port_tb.sv
	xvlog -sv $<

xsim.dir/dcmac_port_tb/xsimk: xsim.dir/work/ethernet_flow_dcmac_port.sdb xsim.dir/work/ethernet_flow_dcmac_port_bd.sdb xsim.dir/work/ethernet_flow_dcmac_monitor.sdb xsim.dir/work/ethernet_flow_application_monitor.sdb xsim.dir/work/ethernet_flow_dcmac_port_tb.sdb xsim.dir/work/ethernet_flow_dcmac_rx.sdb xsim.dir/work/ethernet_flow_dcmac_tx.sdb xsim.dir/work/ethernet_flow_control_s_axi.sdb xsim.dir/work/ethernet_flow_sync_bus.sdb xsim.dir/work/ethernet_flow_register_slice.sdb xsim.dir/work/ethernet_flow_padding.sdb xsim.dir/work/ethernet_flow_tx_guard.sdb xsim.dir/work/ethernet_flow_io.sdb xsim.dir/work/ethernet_flow_filter.sdb xsim.dir/work/ethernet_flow_pause.sdb xsim.dir/work/xpm_cdc_single.sdb xsim.dir/work/xpm_memory_base.sdb xsim.dir/work/xpm_fifo_axis.sdb xsim.dir/work/glbl.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical ethernet_flow_dcmac_port_tb glbl -s dcmac_port_tb

dcmac_port_tb: xsim.dir/dcmac_port_tb/xsimk

run_dcmac_port_tb: dcmac_port_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tests/rtl/tcl/run_dcmac_port_tb.tcl dcmac_port_tb --wdb dcmac_port_tb.wdb

xsim.dir/work/ethernet_flow_dcmac_rx.sdb: $(ETHERNET_FLOW_DIR)/rtl/mac/dcmac/ethernet_flow_dcmac_rx.sv
	xvlog -sv $<

xsim.dir/work/ethernet_flow_dcmac_tx.sdb: $(ETHERNET_FLOW_DIR)/rtl/mac/dcmac/ethernet_flow_dcmac_tx.sv
	xvlog -sv $<

xsim.dir/work/ethernet_flow_dcmac_tb.sdb: $(ETHERNET_FLOW_DIR)/tests/rtl/ethernet_flow_dcmac_tb.sv
	xvlog -sv $<

xsim.dir/dcmac_tb/xsimk: xsim.dir/work/ethernet_flow_dcmac_rx.sdb xsim.dir/work/ethernet_flow_dcmac_tx.sdb xsim.dir/work/ethernet_flow_dcmac_tb.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical ethernet_flow_dcmac_tb -s dcmac_tb

dcmac_tb: xsim.dir/dcmac_tb/xsimk

run_dcmac_tb: dcmac_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tests/rtl/tcl/run_dcmac_tb.tcl dcmac_tb --wdb dcmac_tb.wdb

.PHONY: io_tb run_io_tb

xsim.dir/work/ethernet_flow_io.sdb: $(ETHERNET_FLOW_DIR)/rtl/core/ethernet_flow_io.v $(BUILD_DIR)/rtl/ethernet_flow_define.v
	xvlog $< -i $(BUILD_DIR)/rtl

xsim.dir/work/ethernet_flow_io_tb.sdb: $(ETHERNET_FLOW_DIR)/tests/rtl/ethernet_flow_io_tb.sv $(BUILD_DIR)/rtl/ethernet_flow_define.v
	xvlog -sv $< -i $(BUILD_DIR)/rtl

xsim.dir/io_tb_$(STREAM_TEST_WIDTH)/xsimk: xsim.dir/work/ethernet_flow_io.sdb xsim.dir/work/ethernet_flow_io_tb.sdb xsim.dir/work/ethernet_flow_filter.sdb xsim.dir/work/xpm_cdc_single.sdb xsim.dir/work/xpm_memory_base.sdb xsim.dir/work/xpm_fifo_axis.sdb xsim.dir/work/glbl.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical -generic_top DATA_WIDTH=$(STREAM_TEST_WIDTH) ethernet_flow_io_tb glbl -s io_tb_$(STREAM_TEST_WIDTH)

io_tb: xsim.dir/io_tb_$(STREAM_TEST_WIDTH)/xsimk

run_io_tb: io_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tests/rtl/tcl/run_io_tb.tcl io_tb_$(STREAM_TEST_WIDTH) --wdb io_tb_$(STREAM_TEST_WIDTH).wdb

xsim.dir/dcmac_io_tb/xsimk: xsim.dir/work/ethernet_flow_io.sdb xsim.dir/work/ethernet_flow_io_tb.sdb xsim.dir/work/ethernet_flow_filter.sdb xsim.dir/work/ethernet_flow_dcmac_rx.sdb xsim.dir/work/ethernet_flow_dcmac_tx.sdb xsim.dir/work/xpm_cdc_single.sdb xsim.dir/work/xpm_memory_base.sdb xsim.dir/work/xpm_fifo_axis.sdb xsim.dir/work/glbl.sdb
	xelab -mt 4 -timescale 1ns/1ps -debug typical -generic_top DATA_WIDTH=1024 -generic_top DCMAC_LOOPBACK=1 ethernet_flow_io_tb glbl -s dcmac_io_tb

dcmac_io_tb: xsim.dir/dcmac_io_tb/xsimk

run_dcmac_io_tb: dcmac_io_tb
	xsim --tclbatch $(ETHERNET_FLOW_DIR)/tests/rtl/tcl/run_io_tb.tcl dcmac_io_tb --wdb dcmac_io_tb.wdb

xsim.dir/work/ethernet_flow_0.sdb: $(RTL_HW_EMU_SRC_0)
	xvlog $(filter %.v,$(filter-out %_define.v,$(RTL_HW_EMU_SRC_0))) -i $(BUILD_DIR)/rtl/hw_emu
	xvlog -sv $(filter %.sv,$(RTL_HW_EMU_SRC_0)) -i $(BUILD_DIR)/rtl/hw_emu

xsim.dir/work/ethernet_flow_hw_emu_tb.sdb: $(ETHERNET_FLOW_DIR)/tests/rtl/ethernet_flow_hw_emu_tb.sv $(BUILD_DIR)/rtl/hw_emu/ethernet_flow_define.v
	xvlog -sv $< -i $(BUILD_DIR)/rtl/hw_emu

xsim.dir/work/xsc/dpi.so: $(ETHERNET_FLOW_DIR)/rtl/mac/stub/ethernet_flow_dpi.c $(ETHERNET_FLOW_DIR)/include/ethernet_flow_pipe.h
	xsc $<

xsim.dir/hw_emu_tb/xsimk: xsim.dir/work/xpm_cdc_single.sdb xsim.dir/work/xpm_memory_base.sdb xsim.dir/work/xpm_fifo_axis.sdb xsim.dir/work/glbl.sdb xsim.dir/work/ethernet_flow_0.sdb xsim.dir/work/ethernet_flow_hw_emu_tb.sdb xsim.dir/work/xsc/dpi.so
	xelab -mt 4 -timescale 1ns/1ps -debug typical -sv_lib dpi ethernet_flow_hw_emu_tb glbl -s hw_emu_tb

hw_emu_tb: xsim.dir/hw_emu_tb/xsimk

run_hw_emu_tb: hw_emu_tb
	rm -rf $(HW_EMU_TB_PIPE_DIR)
	$(ETHERNET_FLOW_DIR)/tools/topomux loopback 1 --links-per-fpga 1 --backend emulation --base-dir $(HW_EMU_TB_PIPE_DIR) | bash -e
	ETHERNET_FLOW_PIPE_DIR=$(HW_EMU_TB_PIPE_DIR) ETHERNET_FLOW_RANK=0 xsim --tclbatch $(ETHERNET_FLOW_DIR)/tests/rtl/tcl/run_hw_emu_tb.tcl hw_emu_tb --wdb hw_emu_tb.wdb

run_hw_emu_tb_gui: hw_emu_tb
	rm -rf $(HW_EMU_TB_PIPE_DIR)
	$(ETHERNET_FLOW_DIR)/tools/topomux loopback 1 --links-per-fpga 1 --backend emulation --base-dir $(HW_EMU_TB_PIPE_DIR) | bash -e
	ETHERNET_FLOW_PIPE_DIR=$(HW_EMU_TB_PIPE_DIR) ETHERNET_FLOW_RANK=0 xsim --gui hw_emu_tb

