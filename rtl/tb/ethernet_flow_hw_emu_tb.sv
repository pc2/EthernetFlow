/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`timescale 1ns/1ps
`default_nettype none
`include "ethernet_flow_define.v"

// Verifies the hw_emu kernel top, frames written to tx_axis leave through the pipe stub,
// return over a loopback pipe and arrive on rx_axis with the padding applied,
// and the frame counters and MAC statistics account for them.
// The pipe directory of the port must be prepared as a loopback before the run.
module ethernet_flow_hw_emu_tb();
    localparam real CLK_PERIOD_NS = 3.333;
    localparam integer TIMEOUT_CYCLES = 20000;
    localparam integer PAD_BYTES = `ETHERNET_FLOW_PADDING_MODE == 2 ? 64 :
                                   (`ETHERNET_FLOW_PADDING_MODE == 1 ? 60 : 0);
    localparam [11:0] LINK_STATUS_ADDRESS = 12'h020;
    localparam [11:0] COUNTERS_ADDRESS = 12'h030;
    // rx status, rx aligned and tx enabled
    localparam [31:0] LINK_UP = 32'h0000_4003;
    localparam integer WORD_TX_FRAMES = 0;
    localparam integer WORD_RX_FRAMES = 1;
    localparam integer WORD_RX_PACKETS = 9;
    localparam integer WORD_RX_BYTES = 13;
    localparam integer WORD_TX_PACKETS = 28;
    localparam integer WORD_TX_BYTES = 32;

    reg ap_clk = 1'b0;
    reg ap_rst_n = 1'b0;

    reg  [511:0] tx_tdata = 512'b0;
    reg  [63:0]  tx_tkeep = 64'b0;
    reg          tx_tlast = 1'b0;
    reg          tx_tvalid = 1'b0;
    wire         tx_tready;
    wire [511:0] rx_tdata;
    wire [63:0]  rx_tkeep;
    wire         rx_tlast;
    wire         rx_tvalid;
    reg          rx_tready = 1'b1;

    reg          ARVALID = 1'b0;
    reg  [11:0]  ARADDR = 12'b0;
    wire         ARREADY;
    wire         RVALID;
    reg          RREADY = 1'b0;
    wire [31:0]  RDATA;
    wire [1:0]   RRESP;
    wire         AWREADY;
    wire         WREADY;
    wire         BVALID;
    wire [1:0]   BRESP;

    integer cycles;
    integer polls;
    integer sent_bytes;
    reg [31:0] value;
    reg [511:0] frame_a;
    reg [511:0] frame_b0;
    reg [511:0] frame_b1;
    reg [511:0] frame_b2;
    reg [511:0] frame_c;

    always #(CLK_PERIOD_NS / 2.0) ap_clk = ~ap_clk;

    ethernet_flow_0 dut (
        .ap_clk(ap_clk),
        .ap_rst_n(ap_rst_n),
        .rx_axis_tdata(rx_tdata),
        .rx_axis_tvalid(rx_tvalid),
        .rx_axis_tready(rx_tready),
        .rx_axis_tlast(rx_tlast),
        .rx_axis_tkeep(rx_tkeep),
        .tx_axis_tdata(tx_tdata),
        .tx_axis_tvalid(tx_tvalid),
        .tx_axis_tready(tx_tready),
        .tx_axis_tlast(tx_tlast),
        .tx_axis_tkeep(tx_tkeep),
        .s_axi_control_awvalid(1'b0),
        .s_axi_control_awready(AWREADY),
        .s_axi_control_awaddr(12'b0),
        .s_axi_control_wvalid(1'b0),
        .s_axi_control_wready(WREADY),
        .s_axi_control_wdata(32'b0),
        .s_axi_control_wstrb(4'b0),
        .s_axi_control_arvalid(ARVALID),
        .s_axi_control_arready(ARREADY),
        .s_axi_control_araddr(ARADDR),
        .s_axi_control_rvalid(RVALID),
        .s_axi_control_rready(RREADY),
        .s_axi_control_rdata(RDATA),
        .s_axi_control_rresp(RRESP),
        .s_axi_control_bvalid(BVALID),
        .s_axi_control_bready(1'b0),
        .s_axi_control_bresp(BRESP)
    );

    // Byte i of a frame beat carries i + seed, bytes outside keep are zero.
    function automatic [511:0] pattern(input integer bytes, input integer seed);
        integer i;
        begin
            pattern = 512'b0;
            for (i = 0; i < bytes; i = i + 1) pattern[8*i +: 8] = i + seed;
        end
    endfunction

    function automatic [63:0] keep_of(input integer bytes);
        integer i;
        begin
            keep_of = 64'b0;
            for (i = 0; i < bytes; i = i + 1) keep_of[i] = 1'b1;
        end
    endfunction

    // Frames shorter than the padding length grow to it, the MAC in loopback returns them unchanged.
    function automatic integer padded(input integer bytes);
        padded = bytes < PAD_BYTES ? PAD_BYTES : bytes;
    endfunction

    task automatic axi_read;
        input [11:0] address;
        output [31:0] data;
        begin
            @(negedge ap_clk);
            ARADDR = address;
            ARVALID = 1'b1;
            RREADY = 1'b1;
            cycles = 0;
            while (!ARREADY && cycles < TIMEOUT_CYCLES) begin
                @(negedge ap_clk);
                cycles = cycles + 1;
            end
            if (!ARREADY) $fatal(1, "ARREADY timeout at 0x%03h", address);
            @(posedge ap_clk);
            #0.001;
            ARVALID = 1'b0;
            cycles = 0;
            while (!RVALID && cycles < TIMEOUT_CYCLES) begin
                @(posedge ap_clk);
                #0.001;
                cycles = cycles + 1;
            end
            if (!RVALID) $fatal(1, "RVALID timeout at 0x%03h", address);
            data = RDATA;
            @(negedge ap_clk);
            RREADY = 1'b0;
            ARADDR = 12'b0;
        end
    endtask

    task automatic read_counter;
        input integer word;
        input [31:0] expected;
        input [255:0] name;
        begin
            axi_read(COUNTERS_ADDRESS + word * 4, value);
            if (value !== expected) $fatal(1, "%0s: counter word %0d is %0d, expected %0d", name, word, value, expected);
        end
    endtask

    task automatic send_beat;
        input [511:0] data;
        input [63:0] keep;
        input last;
        begin
            @(negedge ap_clk);
            tx_tdata = data;
            tx_tkeep = keep;
            tx_tlast = last;
            tx_tvalid = 1'b1;
            cycles = 0;
            while (!tx_tready && cycles < TIMEOUT_CYCLES) begin
                @(negedge ap_clk);
                cycles = cycles + 1;
            end
            if (!tx_tready) $fatal(1, "transmit beat was not accepted");
            @(posedge ap_clk);
            #0.001;
            tx_tvalid = 1'b0;
            tx_tlast = 1'b0;
        end
    endtask

    task automatic expect_beat;
        input [511:0] data;
        input [63:0] keep;
        input last;
        input [255:0] name;
        begin
            @(negedge ap_clk);
            cycles = 0;
            while (!rx_tvalid && cycles < TIMEOUT_CYCLES) begin
                @(negedge ap_clk);
                cycles = cycles + 1;
            end
            if (!rx_tvalid) $fatal(1, "%0s: no beat was received", name);
            if (rx_tkeep !== keep) $fatal(1, "%0s: keep 0x%016h, expected 0x%016h", name, rx_tkeep, keep);
            if (rx_tlast !== last) $fatal(1, "%0s: last %0d, expected %0d", name, rx_tlast, last);
            if (rx_tdata !== data) $fatal(1, "%0s: data mismatch", name);
            @(posedge ap_clk);
            #0.001;
        end
    endtask

    initial begin
        // glbl holds the xpm synchronizers in reset for the first 100 ns.
        #120;
        repeat (20) @(posedge ap_clk);
        @(negedge ap_clk);
        ap_rst_n = 1'b1;

        polls = 0;
        value = 32'b0;
        while ((value & LINK_UP) !== LINK_UP && polls < 2000) begin
            axi_read(LINK_STATUS_ADDRESS, value);
            polls = polls + 1;
        end
        if ((value & LINK_UP) !== LINK_UP) $fatal(1, "link did not come up, status 0x%08h", value);

        cycles = 0;
        while (!tx_tready && cycles < TIMEOUT_CYCLES) begin
            @(negedge ap_clk);
            cycles = cycles + 1;
        end
        if (!tx_tready) $fatal(1, "transmit not ready after link up");

        // A short single beat frame, a three beat frame and a full beat frame.
        frame_a = pattern(20, 1);
        frame_b0 = pattern(64, 2);
        frame_b1 = pattern(64, 3);
        frame_b2 = pattern(20, 4);
        frame_c = pattern(64, 5);
        sent_bytes = padded(20) + 64 + 64 + 20 + 64;

        send_beat(frame_a, keep_of(20), 1'b1);
        expect_beat(frame_a, keep_of(padded(20)), 1'b1, "short frame");

        send_beat(frame_b0, keep_of(64), 1'b0);
        send_beat(frame_b1, keep_of(64), 1'b0);
        send_beat(frame_b2, keep_of(20), 1'b1);
        expect_beat(frame_b0, keep_of(64), 1'b0, "long frame beat 0");
        expect_beat(frame_b1, keep_of(64), 1'b0, "long frame beat 1");
        expect_beat(frame_b2, keep_of(20), 1'b1, "long frame beat 2");

        send_beat(frame_c, keep_of(64), 1'b1);
        expect_beat(frame_c, keep_of(64), 1'b1, "full beat frame");

        @(negedge ap_clk);
        if (rx_tvalid) $fatal(1, "unexpected beat after the last frame");

        // The MAC statistics cross into the kernel clock through the handshake synchronizers.
        repeat (500) @(posedge ap_clk);
        read_counter(WORD_TX_FRAMES, 32'd3, "transmitted frames");
        read_counter(WORD_RX_FRAMES, 32'd3, "received frames");
        read_counter(WORD_TX_PACKETS, 32'd3, "MAC transmitted packets");
        read_counter(WORD_RX_PACKETS, 32'd3, "MAC received packets");
        read_counter(WORD_TX_BYTES, sent_bytes, "MAC transmitted bytes");
        read_counter(WORD_RX_BYTES, sent_bytes, "MAC received bytes");

        $display("PASS: EthernetFlow hw_emu loopback through the pipe stub");
        $finish;
    end
endmodule
`default_nettype wire
