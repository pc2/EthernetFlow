/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`timescale 1ns/1ps
`default_nettype none
`include "ethernet_flow_define.v"

// Verifies the register map, the reset values, the configuration reset and the AXI-Lite protocol of the control block.
module ethernet_flow_control_s_axi_tb();
    localparam real CLK_PERIOD_NS = 3.333;
    localparam integer TIMEOUT_CYCLES = 8;
    localparam integer COUNTER_WORDS = 185;

    reg ACLK = 1'b0;
    reg ARESETn = 1'b0;
    reg [11:0] AWADDR = 12'b0;
    reg AWVALID = 1'b0;
    wire AWREADY;
    reg [31:0] WDATA = 32'b0;
    reg [3:0] WSTRB = 4'b0;
    reg WVALID = 1'b0;
    wire WREADY;
    wire [1:0] BRESP;
    wire BVALID;
    reg BREADY = 1'b0;
    reg [11:0] ARADDR = 12'b0;
    reg ARVALID = 1'b0;
    wire ARREADY;
    wire [31:0] RDATA;
    wire [1:0] RRESP;
    wire RVALID;
    reg RREADY = 1'b0;
    wire core_reset;
    wire counter_reset;
    wire [7:0] control;
    wire [31:0] pause_timing;
    wire [3:0] fec_mode;
    wire [13:0] max_frame;
    wire [2:0] filter_control;
    wire [47:0] filter_own_address;
    wire [`ETHERNET_FLOW_RX_FILTER_GROUPS*48-1:0] filter_group_address;
    wire [`ETHERNET_FLOW_RX_FILTER_GROUPS-1:0] filter_group_valid;

    reg [31:0] mac_info = 32'h03400641;
    reg [31:0] layout = 32'h00b80414;
    reg [31:0] configuration = 32'h01762a55;
    reg [31:0] fifo_thresholds = 32'h02000080;
    reg [31:0] link_status = 32'h00035303;
    reg [7:0] fifo_status = 8'ha5;
    reg [COUNTER_WORDS*32-1:0] counters;
    wire drp_start;
    wire drp_write;
    wire [9:0] drp_address;
    wire [15:0] drp_write_data;
    wire drp_reset;
    reg drp_busy = 1'b1;
    reg [15:0] drp_read_data = 16'h8808;
    integer drp_starts = 0;

    integer cycles;
    integer i;
    reg [31:0] held_rdata;

    always #(CLK_PERIOD_NS / 2.0) ACLK = ~ACLK;

    initial begin
        for (i = 0; i < COUNTER_WORDS; i = i + 1) begin
            counters[i*32 +: 32] = (i + 1) * 32'h01010101;
        end
    end

    ethernet_flow_control_s_axi #(.COUNTER_WORDS(COUNTER_WORDS)) dut (
        .ACLK(ACLK),
        .ARESETn(ARESETn),
        .AWADDR(AWADDR),
        .AWVALID(AWVALID),
        .AWREADY(AWREADY),
        .WDATA(WDATA),
        .WSTRB(WSTRB),
        .WVALID(WVALID),
        .WREADY(WREADY),
        .BRESP(BRESP),
        .BVALID(BVALID),
        .BREADY(BREADY),
        .ARADDR(ARADDR),
        .ARVALID(ARVALID),
        .ARREADY(ARREADY),
        .RDATA(RDATA),
        .RRESP(RRESP),
        .RVALID(RVALID),
        .RREADY(RREADY),
        .core_reset(core_reset),
        .counter_reset(counter_reset),
        .control(control),
        .pause_timing(pause_timing),
        .fec_mode(fec_mode),
        .max_frame(max_frame),
        .filter_control(filter_control),
        .filter_own_address(filter_own_address),
        .filter_group_address(filter_group_address),
        .filter_group_valid(filter_group_valid),
        .mac_info(mac_info),
        .layout(layout),
        .configuration(configuration),
        .fifo_thresholds(fifo_thresholds),
        .link_status(link_status),
        .fifo_status(fifo_status),
        .counters(counters),
        .gt_rx_reset(), .gt_reset_done(8'b0),
        .drp_start(drp_start),
        .drp_write(drp_write),
        .drp_address(drp_address),
        .drp_write_data(drp_write_data),
        .drp_reset(drp_reset),
        .drp_busy(drp_busy),
        .drp_read_data(drp_read_data)
    );

    always @(posedge ACLK) begin
        if (drp_start) drp_starts = drp_starts + 1;
    end

    task automatic axi_read;
        input [11:0] address;
        input [31:0] expected;
        input integer backpressure_cycles;
        begin
            @(negedge ACLK);
            ARADDR = address;
            ARVALID = 1'b1;
            RREADY = 1'b0;

            cycles = 0;
            while (!ARREADY && cycles < TIMEOUT_CYCLES) begin
                @(negedge ACLK);
                cycles = cycles + 1;
            end
            if (!ARREADY)
                $fatal(1, "ARREADY timeout at 0x%03h", address);

            @(posedge ACLK);
            #0.001;
            ARVALID = 1'b0;

            cycles = 0;
            while (!RVALID && cycles < TIMEOUT_CYCLES) begin
                @(posedge ACLK);
                #0.001;
                cycles = cycles + 1;
            end
            if (!RVALID)
                $fatal(1, "RVALID timeout at 0x%03h", address);
            if (RRESP !== 2'b00)
                $fatal(1, "RRESP at 0x%03h was %02b", address, RRESP);
            if (RDATA !== expected)
                $fatal(1, "read 0x%03h returned 0x%08h, expected 0x%08h",
                       address, RDATA, expected);

            held_rdata = RDATA;
            repeat (backpressure_cycles) begin
                @(posedge ACLK);
                #0.001;
                if (!RVALID || RDATA !== held_rdata)
                    $fatal(1, "read response changed under backpressure at 0x%03h",
                           address);
            end

            @(negedge ACLK);
            RREADY = 1'b1;
            @(posedge ACLK);
            #0.001;
            @(negedge ACLK);
            RREADY = 1'b0;
            ARADDR = 12'b0;

            @(posedge ACLK);
            #0.001;
            if (RVALID)
                $fatal(1, "read response did not retire at 0x%03h", address);
        end
    endtask

    task automatic axi_write;
        input [11:0] address;
        input [31:0] data;
        input [3:0] strobe;
        begin
            @(negedge ACLK);
            AWADDR = address;
            AWVALID = 1'b1;
            cycles = 0;
            while (!AWREADY && cycles < TIMEOUT_CYCLES) begin
                @(negedge ACLK);
                cycles = cycles + 1;
            end
            if (!AWREADY)
                $fatal(1, "AWREADY timeout at 0x%03h", address);
            @(posedge ACLK);
            #0.001;
            AWVALID = 1'b0;

            @(negedge ACLK);
            WDATA = data;
            WSTRB = strobe;
            WVALID = 1'b1;
            cycles = 0;
            while (!WREADY && cycles < TIMEOUT_CYCLES) begin
                @(negedge ACLK);
                cycles = cycles + 1;
            end
            if (!WREADY)
                $fatal(1, "WREADY timeout at 0x%03h", address);
            @(posedge ACLK);
            #0.001;
            WVALID = 1'b0;

            cycles = 0;
            while (!BVALID && cycles < TIMEOUT_CYCLES) begin
                @(posedge ACLK);
                #0.001;
                cycles = cycles + 1;
            end
            if (!BVALID)
                $fatal(1, "BVALID timeout at 0x%03h", address);
            if (BRESP !== 2'b00)
                $fatal(1, "BRESP at 0x%03h was %02b", address, BRESP);
            @(negedge ACLK);
            BREADY = 1'b1;
            @(posedge ACLK);
            #0.001;
            @(negedge ACLK);
            BREADY = 1'b0;
        end
    endtask

    initial begin
        repeat (4) @(posedge ACLK);
        #0.001;
        if (core_reset !== 1'b0 || counter_reset !== 1'b0)
            $fatal(1, "reset outputs were not reset");
        if (control !== {`ETHERNET_FLOW_PAUSE_CLASS, 2'b11, 2'b00})
            $fatal(1, "control reset value was %08b", control);
        if (pause_timing !== {`ETHERNET_FLOW_PAUSE_REFRESH, `ETHERNET_FLOW_PAUSE_QUANTA})
            $fatal(1, "pause timing reset value was 0x%08h", pause_timing);
        if (fec_mode !== `ETHERNET_FLOW_FEC || max_frame !== `ETHERNET_FLOW_MAX_FRAME)
            $fatal(1, "FEC mode %0d or max frame %0d after reset", fec_mode, max_frame);

        @(negedge ACLK);
        ARESETn = 1'b1;
        repeat (2) @(posedge ACLK);

        // The host identifies the kernel by these four words before anything else.
        axi_read(12'h000, 32'h45464c57, 0);
        axi_read(12'h004, 32'd1, 0);
        axi_read(12'h008, mac_info, 1);
        axi_read(12'h00c, layout, 0);

        // EthernetFlow::read_configuration() performs these two reads.
        axi_read(12'h018, configuration, 3);
        axi_read(12'h01c, fifo_thresholds, 0);
        axi_read(12'h020, link_status, 1);
        axi_read(12'h024, {24'b0, control}, 0);
        axi_read(12'h028, pause_timing, 0);
        axi_read(12'h02c, {24'b0, fifo_status}, 0);

        // The counter words follow the monitor order from 0x400 on, nothing answers below or after them.
        axi_read(12'h0fc, 32'b0, 0);
        axi_read(12'h400, counters[0 +: 32], 0);
        axi_read(12'h428, counters[10*32 +: 32], 2);
        axi_read(12'h6d4, counters[181*32 +: 32], 0);
        axi_read(12'h6e0, counters[184*32 +: 32], 0);
        axi_read(12'h6e4, 32'b0, 0);

        // Bit 0 of the control register is reserved and stays zero.
        axi_write(12'h024, 32'h000000b3, 4'b0001);
        if (control !== 8'hb2)
            $fatal(1, "control write failed, control is %08b", control);
        axi_read(12'h024, 32'h000000b2, 0);

        axi_write(12'h040, 32'h00000002, 4'b0001);
        if (fec_mode !== 4'd2)
            $fatal(1, "FEC mode write failed");
        axi_read(12'h040, 32'h00000002, 0);
        axi_write(12'h044, 32'h000005dc, 4'b0011);
        if (max_frame !== 14'd1500)
            $fatal(1, "max frame write failed, max frame is %0d", max_frame);
        axi_read(12'h044, 32'h000005dc, 0);

        axi_write(12'h028, 32'h12345678, 4'b1111);
        if (pause_timing !== 32'h12345678)
            $fatal(1, "pause timing write failed");
        axi_write(12'h028, 32'hffffabcd, 4'b0011);
        if (pause_timing !== 32'h1234abcd)
            $fatal(1, "pause timing byte strobes failed, value is 0x%08h", pause_timing);

        // The filter starts as built without any accepted address.
        if (filter_control !== {2'b00, `ETHERNET_FLOW_RX_FILTER} || filter_own_address !== 48'b0 ||
            filter_group_valid !== {`ETHERNET_FLOW_RX_FILTER_GROUPS{1'b0}})
            $fatal(1, "filter reset values are wrong");
        axi_read(12'h100, {29'b0, 2'b00, `ETHERNET_FLOW_RX_FILTER}, 0);
        axi_write(12'h100, 32'h00000005, 4'b0001);
        if (filter_control !== 3'b101)
            $fatal(1, "filter control write failed");
        axi_write(12'h104, 32'h04050607, 4'b1111);
        axi_write(12'h108, 32'h00000203, 4'b1111);
        if (filter_own_address !== 48'h020304050607)
            $fatal(1, "own address is 0x%012h", filter_own_address);
        axi_read(12'h108, 32'h00000203, 0);

        // Group entry 1 sits at 0x118 and 0x11c, its valid bit is bit 31 of the high word.
        axi_write(12'h118, 32'h00000001, 4'b1111);
        axi_write(12'h11c, 32'h80000300, 4'b1111);
        if (filter_group_address[48 +: 48] !== 48'h030000000001 || filter_group_valid !== 2)
            $fatal(1, "group entry 1 write failed");
        axi_read(12'h11c, 32'h80000300, 0);
        axi_write(12'h11c, 32'h00000000, 4'b1000);
        if (filter_group_valid !== 0 || filter_group_address[48 +: 48] !== 48'h030000000001)
            $fatal(1, "clearing the valid bit changed more than the valid bit");

        // A write to the DRP command starts one access with its address and direction, the status shows the bridge.
        if (drp_reset !== 1'b0 || drp_starts !== 0)
            $fatal(1, "DRP reset values are wrong");
        axi_write(12'h034, 32'h00000102, 4'b0011);
        axi_write(12'h030, 32'h0001001e, 4'b1111);
        if (drp_starts !== 1 || drp_address !== 10'h01e || drp_write !== 1'b1 || drp_write_data !== 16'h0102)
            $fatal(1, "DRP write command failed, %0d starts", drp_starts);
        axi_read(12'h030, 32'h0001001e, 0);
        axi_read(12'h034, 32'h00000102, 0);
        axi_read(12'h038, 32'h80008808, 0);
        axi_write(12'h03c, 32'h00000001, 4'b0001);
        if (drp_reset !== 1'b1)
            $fatal(1, "DRP reset was not set");
        axi_read(12'h03c, 32'h00000001, 0);
        axi_write(12'h03c, 32'h00000000, 4'b0001);
        if (drp_reset !== 1'b0 || drp_starts !== 1)
            $fatal(1, "DRP reset was not cleared or another access started");

        axi_write(12'h010, 32'h00000001, 4'b0001);
        if (core_reset !== 1'b1)
            $fatal(1, "core reset was not set");
        axi_write(12'h010, 32'h00000000, 4'b0001);
        if (core_reset !== 1'b0)
            $fatal(1, "core reset was not cleared");

        axi_write(12'h014, 32'h00000001, 4'b0001);
        if (counter_reset !== 1'b1)
            $fatal(1, "counter reset was not set");
        axi_write(12'h014, 32'h00000000, 4'b0001);
        if (counter_reset !== 1'b0)
            $fatal(1, "counter reset was not cleared");

        // A configuration reset returns every setting to its build default, bit 0 of the same write sets the core reset.
        axi_write(12'h118, 32'h00000001, 4'b1111);
        axi_write(12'h11c, 32'h80000300, 4'b1111);
        axi_write(12'h03c, 32'h00000001, 4'b0001);
        if (control === {`ETHERNET_FLOW_PAUSE_CLASS, 2'b11, 2'b00} || filter_own_address === 48'b0 ||
            filter_group_valid === 0 || fec_mode === `ETHERNET_FLOW_FEC || drp_reset !== 1'b1)
            $fatal(1, "the settings did not differ from their defaults before the configuration reset");
        axi_write(12'h010, 32'h00000003, 4'b0001);
        if (control !== {`ETHERNET_FLOW_PAUSE_CLASS, 2'b11, 2'b00} ||
            pause_timing !== {`ETHERNET_FLOW_PAUSE_REFRESH, `ETHERNET_FLOW_PAUSE_QUANTA} ||
            fec_mode !== `ETHERNET_FLOW_FEC || max_frame !== `ETHERNET_FLOW_MAX_FRAME ||
            filter_control !== {2'b00, `ETHERNET_FLOW_RX_FILTER} || filter_own_address !== 48'b0 ||
            filter_group_valid !== 0 || drp_reset !== 1'b0)
            $fatal(1, "the configuration reset left a setting changed");
        if (core_reset !== 1'b1)
            $fatal(1, "the core reset bit of the configuration reset write was lost");
        axi_read(12'h010, 32'h00000001, 0);
        axi_write(12'h010, 32'h00000000, 4'b0001);
        if (core_reset !== 1'b0)
            $fatal(1, "core reset was not cleared after the configuration reset");

        $display("PASS: EthernetFlow AXI-Lite register map");
        $finish;
    end

    initial begin
        #(CLK_PERIOD_NS * 1000.0);
        $fatal(1, "testbench timeout");
    end
endmodule

`default_nettype wire
