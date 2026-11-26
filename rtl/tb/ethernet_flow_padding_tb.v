/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`timescale 1ns/1ps
`default_nettype none

// Verifies that short single beat frames are padded to 60 bytes, that a beat before the last leaves whole whatever its keep says,
// and that nothing else changes.
module ethernet_flow_padding_tb #(
    parameter integer DATA_WIDTH = 512
)();
    localparam real CLK_PERIOD_NS = 3.333;
    localparam integer KEEP_WIDTH = DATA_WIDTH / 8;

    reg clk = 1'b0;
    reg rst_n = 1'b0;
    reg [DATA_WIDTH-1:0] tdata = 0;
    reg [KEEP_WIDTH-1:0] tkeep = 0;
    reg tlast = 1'b0;
    reg tvalid = 1'b0;
    wire tready;
    wire [DATA_WIDTH-1:0] out_tdata;
    wire [KEEP_WIDTH-1:0] out_tkeep;
    wire out_tlast;
    wire out_tvalid;

    reg [DATA_WIDTH-1:0] pattern;
    integer i;

    always #(CLK_PERIOD_NS / 2.0) clk = ~clk;

    ethernet_flow_padding #(.DATA_WIDTH(DATA_WIDTH)) dut (
        .clk(clk),
        .rst_n(rst_n),
        .s_axis_tdata(tdata),
        .s_axis_tkeep(tkeep),
        .s_axis_tlast(tlast),
        .s_axis_tvalid(tvalid),
        .s_axis_tready(tready),
        .m_axis_tdata(out_tdata),
        .m_axis_tkeep(out_tkeep),
        .m_axis_tlast(out_tlast),
        .m_axis_tvalid(out_tvalid),
        .m_axis_tready(1'b1)
    );

    function [DATA_WIDTH-1:0] padded;
        input [DATA_WIDTH-1:0] data;
        input [KEEP_WIDTH-1:0] keep;
        integer b;
        begin
            for (b = 0; b < KEEP_WIDTH; b = b + 1) begin
                padded[b*8 +: 8] = keep[b] ? data[b*8 +: 8] : 8'h00;
            end
        end
    endfunction

    task automatic beat;
        input [KEEP_WIDTH-1:0] keep;
        input last;
        input [KEEP_WIDTH-1:0] expected_keep;
        begin
            @(negedge clk);
            tdata = pattern;
            tkeep = keep;
            tlast = last;
            tvalid = 1'b1;
            #0.001;
            if (tready !== 1'b1 || out_tvalid !== 1'b1 || out_tlast !== last)
                $fatal(1, "handshake signals were not passed through");
            if (out_tkeep !== expected_keep)
                $fatal(1, "keep mismatch for keep 0x%016h: %016h", keep, out_tkeep);
            if (out_tdata !== (last && expected_keep !== keep ? padded(pattern, keep) : pattern))
                $fatal(1, "data mismatch for keep 0x%016h", keep);
            @(posedge clk);
            #0.001;
            tvalid = 1'b0;
        end
    endtask

    initial begin
        for (i = 0; i < KEEP_WIDTH; i = i + 1) begin
            pattern[i*8 +: 8] = 8'h80 | i[7:0];
        end
        repeat (2) @(posedge clk);
        @(negedge clk);
        rst_n = 1'b1;
        @(posedge clk);

        // A 20 byte frame is padded to 60 bytes.
        beat(64'h00000000000fffff, 1'b1, 64'h0fffffffffffffff);
        // A 59 byte frame is padded to 60 bytes.
        beat(64'h07ffffffffffffff, 1'b1, 64'h0fffffffffffffff);
        // A two beat frame keeps its short last beat.
        beat({KEEP_WIDTH{1'b1}}, 1'b0, {KEEP_WIDTH{1'b1}});
        beat(64'h000000000000000f, 1'b1, 64'h000000000000000f);
        // A beat before the last leaves whole with its data, only the last beat keeps its keep.
        beat(64'h00000000ffff00ff, 1'b0, {KEEP_WIDTH{1'b1}});
        beat(64'h0000000000000000, 1'b0, {KEEP_WIDTH{1'b1}});
        beat(64'h00000000000000ff, 1'b1, 64'h00000000000000ff);
        // Frames of 60 and 62 bytes are unchanged.
        beat(64'h0fffffffffffffff, 1'b1, 64'h0fffffffffffffff);
        beat(64'h3fffffffffffffff, 1'b1, 64'h3fffffffffffffff);
        // A full beat is unchanged.
        beat({KEEP_WIDTH{1'b1}}, 1'b1, {KEEP_WIDTH{1'b1}});

        $display("PASS: EthernetFlow padding of short frames");
        $finish;
    end

    initial begin
        #(CLK_PERIOD_NS * 100.0);
        $fatal(1, "testbench timeout");
    end
endmodule

`default_nettype wire
