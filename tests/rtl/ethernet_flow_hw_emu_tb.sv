/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`timescale 1ns/1ps
`default_nettype none
`include "ethernet_flow_define.v"

// Verifies the hw_emu kernel top, frames written to tx_axis leave through the pipe stub,
// return over a loopback pipe and arrive on rx_axis with the padding applied,
// the receive filter passes the own address and joined groups and holds back the rest,
// and the frame counters and MAC statistics account for them,
// the DRP registers reach the attribute memory of the stub, the kernel identifies itself,
// an aborted frame and a frame above the length limit arrive with the error mark,
// and only frames whose source is not the own address count as foreign.
// The pipe directory of the port must be prepared as a loopback before the run.
module ethernet_flow_hw_emu_tb();
    localparam real CLK_PERIOD_NS = 3.333;
    localparam integer TIMEOUT_CYCLES = 20000;
    localparam integer PAD_BYTES = 60;
    localparam [11:0] LINK_STATUS_ADDRESS = 12'h020;
    localparam [11:0] COUNTERS_ADDRESS = 12'h400;
    localparam [11:0] DRP_COMMAND_ADDRESS = 12'h030;
    localparam [11:0] DRP_WRITE_DATA_ADDRESS = 12'h034;
    localparam [11:0] DRP_STATUS_ADDRESS = 12'h038;
    localparam [11:0] FILTER_ADDRESS = 12'h100;
    localparam [11:0] OWN_ADDRESS = 12'h104;
    localparam [11:0] GROUPS_ADDRESS = 12'h110;
    localparam integer LAST_GROUP = `ETHERNET_FLOW_RX_FILTER_GROUPS - 1;
    // rx status, rx aligned and tx enabled
    localparam [31:0] LINK_UP = 32'h0000_4003;
    localparam integer WORD_TX_FRAMES = 0;
    localparam integer WORD_RX_FRAMES = 2;
    localparam integer WORD_TX_FIFO_MAX = 6;
    localparam integer WORD_TX_PACKETS = 7;
    localparam integer WORD_TX_BYTES = 11;
    localparam integer WORD_TX_MAC_FRAMES = 15;
    localparam integer WORD_TX_UNICAST = 17;
    localparam integer WORD_TX_MULTICAST = 19;
    localparam integer WORD_TX_BROADCAST = 21;
    localparam integer WORD_RX_PACKETS = 47;
    localparam integer WORD_RX_BYTES = 51;
    localparam integer WORD_RX_UNICAST = 55;
    localparam integer WORD_RX_MULTICAST = 57;
    localparam integer WORD_RX_BROADCAST = 59;
    localparam integer WORD_RX_DROPPED = 63;
    localparam integer WORD_RX_FILTERED = 65;
    localparam integer WORD_RX_CUT = 94;
    localparam integer WORD_RX_FIFO_MAX = 171;
    localparam integer WORD_TX_FRAME_ERROR = 39;
    localparam integer WORD_RX_BAD_FCS = 79;
    localparam integer WORD_TX_OVERSIZE = 182;
    localparam integer WORD_RX_MARKED = 183;
    localparam integer WORD_TX_FOREIGN_SOURCE = 184;
    localparam [11:0] MAX_FRAME_ADDRESS = 12'h044;

    reg ap_clk = 1'b0;
    reg ap_rst_n = 1'b0;

    reg  [511:0] tx_tdata = 512'b0;
    reg  [63:0]  tx_tkeep = 64'b0;
    reg          tx_tlast = 1'b0;
    reg          tx_tuser = 1'b0;
    reg          tx_tvalid = 1'b0;
    wire         tx_tready;
    wire [511:0] rx_tdata;
    wire [63:0]  rx_tkeep;
    wire         rx_tlast;
    wire         rx_tuser;
    wire         rx_tvalid;
    reg          rx_tready = 1'b1;

    reg          ARVALID = 1'b0;
    reg  [11:0]  ARADDR = 12'b0;
    wire         ARREADY;
    wire         RVALID;
    reg          RREADY = 1'b0;
    wire [31:0]  RDATA;
    wire [1:0]   RRESP;
    reg          AWVALID = 1'b0;
    reg  [11:0]  AWADDR = 12'b0;
    wire         AWREADY;
    reg          WVALID = 1'b0;
    reg  [31:0]  WDATA = 32'b0;
    wire         WREADY;
    wire         BVALID;
    reg          BREADY = 1'b0;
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
    reg [511:0] frame_own;
    reg [511:0] foreign_unicast;
    reg [511:0] foreign_group;

    always #(CLK_PERIOD_NS / 2.0) ap_clk = ~ap_clk;

    ethernet_flow_0 dut (
        .ap_clk(ap_clk),
        .ap_rst_n(ap_rst_n),
        .rx_axis_tdata(rx_tdata),
        .rx_axis_tvalid(rx_tvalid),
        .rx_axis_tready(rx_tready),
        .rx_axis_tlast(rx_tlast),
        .rx_axis_tkeep(rx_tkeep),
        .rx_axis_tuser(rx_tuser),
        .tx_axis_tdata(tx_tdata),
        .tx_axis_tvalid(tx_tvalid),
        .tx_axis_tready(tx_tready),
        .tx_axis_tlast(tx_tlast),
        .tx_axis_tkeep(tx_tkeep),
        .tx_axis_tuser(tx_tuser),
        .s_axi_control_awvalid(AWVALID),
        .s_axi_control_awready(AWREADY),
        .s_axi_control_awaddr(AWADDR),
        .s_axi_control_wvalid(WVALID),
        .s_axi_control_wready(WREADY),
        .s_axi_control_wdata(WDATA),
        .s_axi_control_wstrb(4'hf),
        .s_axi_control_arvalid(ARVALID),
        .s_axi_control_arready(ARREADY),
        .s_axi_control_araddr(ARADDR),
        .s_axi_control_rvalid(RVALID),
        .s_axi_control_rready(RREADY),
        .s_axi_control_rdata(RDATA),
        .s_axi_control_rresp(RRESP),
        .s_axi_control_bvalid(BVALID),
        .s_axi_control_bready(BREADY),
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

    // Frames shorter than 60 bytes grow to it, the MAC in loopback returns them unchanged.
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

    // The ready signals are checked before the clock edge that completes the handshake.
    task automatic axi_write;
        input [11:0] address;
        input [31:0] data;
        begin
            @(negedge ap_clk);
            AWADDR = address;
            AWVALID = 1'b1;
            cycles = 0;
            while (!AWREADY && cycles < TIMEOUT_CYCLES) begin
                @(negedge ap_clk);
                cycles = cycles + 1;
            end
            if (!AWREADY) $fatal(1, "AWREADY timeout at 0x%03h", address);
            @(posedge ap_clk);
            #0.001;
            AWVALID = 1'b0;
            @(negedge ap_clk);
            WDATA = data;
            WVALID = 1'b1;
            cycles = 0;
            while (!WREADY && cycles < TIMEOUT_CYCLES) begin
                @(negedge ap_clk);
                cycles = cycles + 1;
            end
            if (!WREADY) $fatal(1, "WREADY timeout at 0x%03h", address);
            @(posedge ap_clk);
            #0.001;
            WVALID = 1'b0;
            BREADY = 1'b1;
            cycles = 0;
            while (!BVALID && cycles < TIMEOUT_CYCLES) begin
                @(posedge ap_clk);
                #0.001;
                cycles = cycles + 1;
            end
            if (!BVALID) $fatal(1, "BVALID timeout at 0x%03h", address);
            @(posedge ap_clk);
            #0.001;
            BREADY = 1'b0;
        end
    endtask

    // An address takes a low word with its last four bytes and a high word with its first two bytes.
    task automatic write_address;
        input [11:0] register;
        input [47:0] address;
        input valid;
        begin
            axi_write(register, address[31:0]);
            axi_write(register + 12'h4, {valid, 15'b0, address[47:32]});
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

    // One DRP access through the registers, value holds the status word with the read data afterwards.
    task automatic drp_access;
        input [9:0] attribute;
        input write;
        input [15:0] data;
        begin
            if (write) axi_write(DRP_WRITE_DATA_ADDRESS, {16'b0, data});
            axi_write(DRP_COMMAND_ADDRESS, {15'b0, write, 6'b0, attribute});
            polls = 0;
            value = 32'h80000000;
            while (value[31] && polls < 100) begin
                axi_read(DRP_STATUS_ADDRESS, value);
                polls = polls + 1;
            end
            if (value[31]) $fatal(1, "DRP access to 0x%03h did not finish", attribute);
        end
    endtask

    task automatic read_counter_nonzero;
        input integer word;
        input [255:0] name;
        begin
            axi_read(COUNTERS_ADDRESS + word * 4, value);
            if (value == 0) $fatal(1, "%0s: counter word %0d is zero", name, word);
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
            tx_tuser = 1'b0;
        end
    endtask

    task automatic expect_beat;
        input [511:0] data;
        input [63:0] keep;
        input last;
        input marked;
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
            if (last && rx_tuser !== marked) $fatal(1, "%0s: error mark %0d, expected %0d", name, rx_tuser, marked);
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
        // Byte i carries i + seed, so the frames go to the group 01:02:03:04:05:06, the own address
        // 02:03:04:05:06:07 and the group 05:06:07:08:09:0a, the other two frames go to a foreign unicast
        // address and a group that was not joined.
        frame_a = pattern(20, 1);
        frame_b0 = pattern(64, 2);
        frame_b1 = pattern(64, 3);
        frame_b2 = pattern(20, 4);
        frame_c = pattern(64, 5);
        foreign_unicast = pattern(64, 8);
        foreign_group = pattern(64, 9);
        sent_bytes = padded(20) + 64 + 64 + 20 + 64;

        axi_write(FILTER_ADDRESS, 32'h3);
        write_address(OWN_ADDRESS, 48'h020304050607, 1'b0);
        write_address(GROUPS_ADDRESS, 48'h010203040506, 1'b1);
        write_address(GROUPS_ADDRESS + LAST_GROUP * 8, 48'h05060708090a, 1'b1);
        axi_read(GROUPS_ADDRESS + LAST_GROUP * 8 + 4, value);
        if (value !== 32'h8000_0506) $fatal(1, "last group entry reads 0x%08h", value);
        // The settings reach the MAC receive clock through the handshake synchronizers.
        repeat (50) @(posedge ap_clk);

        send_beat(frame_a, keep_of(20), 1'b1);
        expect_beat(frame_a, keep_of(padded(20)), 1'b1, 1'b0, "short frame");

        send_beat(foreign_unicast, keep_of(64), 1'b1);
        send_beat(foreign_group, keep_of(64), 1'b1);

        send_beat(frame_b0, keep_of(64), 1'b0);
        send_beat(frame_b1, keep_of(64), 1'b0);
        send_beat(frame_b2, keep_of(20), 1'b1);
        expect_beat(frame_b0, keep_of(64), 1'b0, 1'b0, "long frame beat 0");
        expect_beat(frame_b1, keep_of(64), 1'b0, 1'b0, "long frame beat 1");
        expect_beat(frame_b2, keep_of(20), 1'b1, 1'b0, "long frame beat 2");

        send_beat(frame_c, keep_of(64), 1'b1);
        expect_beat(frame_c, keep_of(64), 1'b1, 1'b0, "full beat frame");

        @(negedge ap_clk);
        if (rx_tvalid) $fatal(1, "unexpected beat after the last frame");

        // The MAC statistics cross into the kernel clock through the handshake synchronizers.
        repeat (500) @(posedge ap_clk);
        read_counter(WORD_TX_FRAMES, 32'd5, "transmitted frames");
        read_counter(WORD_RX_FRAMES, 32'd3, "received frames");
        read_counter(WORD_TX_PACKETS, 32'd5, "MAC transmitted packets");
        read_counter(WORD_RX_PACKETS, 32'd5, "MAC received packets");
        read_counter(WORD_TX_BYTES, sent_bytes + 128, "MAC transmitted bytes");
        read_counter(WORD_RX_BYTES, sent_bytes + 128, "MAC received bytes");
        read_counter(WORD_RX_FILTERED, 32'd2, "filtered frames");
        read_counter(WORD_TX_MAC_FRAMES, 32'd5, "frames handed to the MAC");
        // The frames go to two unicast and three group addresses.
        read_counter(WORD_TX_UNICAST, 32'd2, "MAC transmitted unicast");
        read_counter(WORD_TX_MULTICAST, 32'd3, "MAC transmitted multicast");
        read_counter(WORD_TX_BROADCAST, 32'd0, "MAC transmitted broadcast");
        read_counter(WORD_RX_UNICAST, 32'd2, "MAC received unicast");
        read_counter(WORD_RX_MULTICAST, 32'd3, "MAC received multicast");
        read_counter(WORD_RX_BROADCAST, 32'd0, "MAC received broadcast");
        read_counter(WORD_RX_DROPPED, 32'd0, "dropped frames");
        read_counter(WORD_RX_CUT, 32'd0, "cut frames");
        // The pattern puts bytes 7 to 12 and later in the source, never the own address.
        read_counter(WORD_TX_FOREIGN_SOURCE, 32'd5, "transmitted frames with a foreign source");
        read_counter_nonzero(WORD_TX_FIFO_MAX, "TX FIFO maximum fill");
        read_counter_nonzero(WORD_RX_FIFO_MAX, "RX FIFO maximum fill");

        // The stub answers the opcode of priority pause frames and keeps a new source address.
        drp_access(10'h008, 1'b0, 16'h0);
        if (value[15:0] !== 16'h0101) $fatal(1, "DRP attribute 0x008 reads 0x%04h", value[15:0]);
        drp_access(10'h01e, 1'b1, 16'h0607);
        drp_access(10'h01e, 1'b0, 16'h0);
        if (value[15:0] !== 16'h0607) $fatal(1, "DRP attribute 0x01e reads 0x%04h after a write", value[15:0]);

        // The kernel identifies itself and its counter layout.
        axi_read(12'h000, value);
        if (value !== 32'h45464c57) $fatal(1, "identification reads 0x%08h", value);
        axi_read(12'h004, value);
        if (value !== 32'd1) $fatal(1, "interface version reads %0d", value);
        axi_read(12'h00c, value);
        if (value[31:16] !== 16'd185) $fatal(1, "the layout names %0d counter words", value[31:16]);

        // A frame the application marks leaves with a bad frame check sequence and returns marked.
        @(negedge ap_clk);
        tx_tuser = 1'b1;
        send_beat(frame_b0, keep_of(64), 1'b1);
        expect_beat(frame_b0, keep_of(64), 1'b1, 1'b1, "aborted frame");

        // A frame above the limit ends at the limit with the mark, its third beat never leaves.
        axi_write(MAX_FRAME_ADDRESS, 32'd100);
        repeat (4) @(posedge ap_clk);
        send_beat(frame_b0, keep_of(64), 1'b0);
        send_beat(frame_b1, keep_of(64), 1'b0);
        send_beat(frame_b2, keep_of(20), 1'b1);
        expect_beat(frame_b0, keep_of(64), 1'b0, 1'b0, "cut frame beat 0");
        expect_beat(frame_b1, keep_of(36), 1'b1, 1'b1, "cut frame beat 1");
        send_beat(frame_c, keep_of(64), 1'b1);
        expect_beat(frame_c, keep_of(64), 1'b1, 1'b0, "frame after the cut frame");
        axi_write(MAX_FRAME_ADDRESS, 32'd9216);

        // A frame from the own address passes and does not count as foreign.
        frame_own = frame_c;
        frame_own[95:48] = {8'h07, 8'h06, 8'h05, 8'h04, 8'h03, 8'h02};
        send_beat(frame_own, keep_of(64), 1'b1);
        expect_beat(frame_own, keep_of(64), 1'b1, 1'b0, "frame from the own address");

        repeat (500) @(posedge ap_clk);
        read_counter(WORD_TX_OVERSIZE, 32'd1, "frames cut at the length limit");
        read_counter(WORD_RX_MARKED, 32'd2, "received frames with the error mark");
        read_counter(WORD_TX_FOREIGN_SOURCE, 32'd8, "transmitted frames with a foreign source");
        read_counter(WORD_TX_FRAME_ERROR, 32'd2, "MAC transmit frame errors");
        read_counter(WORD_RX_BAD_FCS, 32'd2, "MAC received bad FCS");

        $display("PASS: EthernetFlow hw_emu loopback through the pipe stub");
        $finish;
    end
endmodule
`default_nettype wire
