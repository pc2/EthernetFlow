/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`timescale 1ns/1ps
`default_nettype none

// Verifies that short single beat frames are padded to the configured length and nothing else changes.
module ethernet_flow_padding_tb();
    localparam real CLK_PERIOD_NS = 3.333;

    reg clk = 1'b0;
    reg rst_n = 1'b0;
    reg [511:0] tdata = 512'b0;
    reg [63:0] tkeep = 64'b0;
    reg tlast = 1'b0;
    reg tvalid = 1'b0;
    wire [2:0] tready;
    wire [511:0] out_tdata [0:2];
    wire [63:0] out_tkeep [0:2];
    wire [2:0] out_tlast;
    wire [2:0] out_tvalid;

    reg [511:0] pattern;
    integer i;

    always #(CLK_PERIOD_NS / 2.0) clk = ~clk;

    genvar mode;
    generate
        for (mode = 0; mode < 3; mode = mode + 1) begin : duts
            ethernet_flow_padding #(.PADDING_MODE(mode)) dut (
                .clk(clk),
                .rst_n(rst_n),
                .s_axis_tdata(tdata),
                .s_axis_tkeep(tkeep),
                .s_axis_tlast(tlast),
                .s_axis_tvalid(tvalid),
                .s_axis_tready(tready[mode]),
                .m_axis_tdata(out_tdata[mode]),
                .m_axis_tkeep(out_tkeep[mode]),
                .m_axis_tlast(out_tlast[mode]),
                .m_axis_tvalid(out_tvalid[mode]),
                .m_axis_tready(1'b1)
            );
        end
    endgenerate

    function [511:0] padded;
        input [511:0] data;
        input [63:0] keep;
        integer b;
        begin
            for (b = 0; b < 64; b = b + 1) begin
                padded[b*8 +: 8] = keep[b] ? data[b*8 +: 8] : 8'h00;
            end
        end
    endfunction

    task automatic beat;
        input [63:0] keep;
        input last;
        input [63:0] expected_keep_0;
        input [63:0] expected_keep_1;
        input [63:0] expected_keep_2;
        begin
            @(negedge clk);
            tdata = pattern;
            tkeep = keep;
            tlast = last;
            tvalid = 1'b1;
            #0.001;
            if (tready !== 3'b111 || out_tvalid !== 3'b111 || out_tlast !== {3{last}})
                $fatal(1, "handshake signals were not passed through");
            if (out_tkeep[0] !== expected_keep_0 || out_tkeep[1] !== expected_keep_1 || out_tkeep[2] !== expected_keep_2)
                $fatal(1, "keep mismatch for keep 0x%016h: %016h %016h %016h",
                       keep, out_tkeep[0], out_tkeep[1], out_tkeep[2]);
            if (out_tdata[0] !== (expected_keep_0 == keep ? pattern : padded(pattern, keep)) ||
                out_tdata[1] !== (expected_keep_1 == keep ? pattern : padded(pattern, keep)) ||
                out_tdata[2] !== (expected_keep_2 == keep ? pattern : padded(pattern, keep)))
                $fatal(1, "data mismatch for keep 0x%016h", keep);
            @(posedge clk);
            #0.001;
            tvalid = 1'b0;
        end
    endtask

    initial begin
        for (i = 0; i < 64; i = i + 1) begin
            pattern[i*8 +: 8] = 8'h80 | i[7:0];
        end
        repeat (2) @(posedge clk);
        @(negedge clk);
        rst_n = 1'b1;
        @(posedge clk);

        // A 20 byte frame is padded to 60 or 64 bytes.
        beat(64'h00000000000fffff, 1'b1, 64'h00000000000fffff, 64'h0fffffffffffffff, 64'hffffffffffffffff);
        // A two beat frame keeps its short last beat.
        beat(64'hffffffffffffffff, 1'b0, 64'hffffffffffffffff, 64'hffffffffffffffff, 64'hffffffffffffffff);
        beat(64'h000000000000000f, 1'b1, 64'h000000000000000f, 64'h000000000000000f, 64'h000000000000000f);
        // A 62 byte frame is long enough for 60 bytes and padded to 64.
        beat(64'h3fffffffffffffff, 1'b1, 64'h3fffffffffffffff, 64'h3fffffffffffffff, 64'hffffffffffffffff);
        // A 60 byte frame is padded only to 64.
        beat(64'h0fffffffffffffff, 1'b1, 64'h0fffffffffffffff, 64'h0fffffffffffffff, 64'hffffffffffffffff);
        // A full beat is unchanged.
        beat(64'hffffffffffffffff, 1'b1, 64'hffffffffffffffff, 64'hffffffffffffffff, 64'hffffffffffffffff);

        $display("PASS: EthernetFlow padding of short frames");
        $finish;
    end

    initial begin
        #(CLK_PERIOD_NS * 100.0);
        $fatal(1, "testbench timeout");
    end
endmodule

`default_nettype wire
