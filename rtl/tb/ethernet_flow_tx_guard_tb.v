/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`timescale 1ns/1ps
`default_nettype none

// Verifies that frames up to the limit pass unchanged with the error mark of the application at their last beat,
// that a longer frame ends at the limit with the error mark while its rest is dropped,
// that the largest limit of the register holds, that a limit below one beat stops after one full beat,
// that the guard holds the stream while the FIFO is full, and that every frame whose source is not a set own address counts once.
module ethernet_flow_tx_guard_tb();
    localparam real CLK_PERIOD_NS = 3.333;
    // The largest limit of the 14 bit register ends in a beat of 63 bytes.
    localparam integer LARGEST_LIMIT = 16383;
    localparam integer LARGEST_BEATS = 256;

    reg clk = 1'b0;
    reg rst_n = 1'b0;
    reg [13:0] max_frame = 14'd1000;
    reg [47:0] own_address = 48'b0;
    // The source the next frames carry in bytes 6 to 11, the first byte most significant.
    reg [47:0] source = 48'b0;
    reg [511:0] tdata = 512'b0;
    reg [63:0] tkeep = 64'b0;
    reg tlast = 1'b0;
    reg tuser = 1'b0;
    reg tvalid = 1'b0;
    wire tready;
    wire [511:0] out_tdata;
    wire [63:0] out_tkeep;
    wire out_tlast;
    wire out_tuser;
    wire out_tvalid;
    reg out_tready = 1'b1;
    wire oversize;
    wire foreign_source;

    always #(CLK_PERIOD_NS / 2.0) clk = ~clk;

    ethernet_flow_tx_guard dut (
        .clk(clk),
        .rst_n(rst_n),
        .max_frame(max_frame),
        .own_address(own_address),
        .s_axis_tdata(tdata),
        .s_axis_tkeep(tkeep),
        .s_axis_tlast(tlast),
        .s_axis_tuser(tuser),
        .s_axis_tvalid(tvalid),
        .s_axis_tready(tready),
        .m_axis_tdata(out_tdata),
        .m_axis_tkeep(out_tkeep),
        .m_axis_tlast(out_tlast),
        .m_axis_tuser(out_tuser),
        .m_axis_tvalid(out_tvalid),
        .m_axis_tready(out_tready),
        .oversize(oversize),
        .foreign_source(foreign_source)
    );

    // The beats that leave the guard, the byte count of every frame and its error mark.
    integer out_beats = 0;
    integer out_bytes = 0;
    integer out_frames = 0;
    integer last_frame_bytes = 0;
    integer last_frame_beats = 0;
    reg last_frame_marked = 1'b0;
    integer oversize_count = 0;
    integer foreign_count = 0;
    integer frame_beats = 0;
    integer k;

    always @(posedge clk) begin
        if (oversize) oversize_count = oversize_count + 1;
        if (foreign_source) foreign_count = foreign_count + 1;
        if (out_tvalid && out_tready) begin
            if (out_tdata[31:0] !== frame_beats) $fatal(1, "beat %0d of a frame carries the data of beat %0d", frame_beats, out_tdata[31:0]);
            if (!out_tlast && out_tkeep !== {64{1'b1}}) $fatal(1, "a beat inside a frame lost bytes");
            for (k = 0; k < 64; k = k + 1) out_bytes = out_bytes + out_tkeep[k];
            out_beats = out_beats + 1;
            frame_beats = frame_beats + 1;
            if (out_tlast) begin
                out_frames = out_frames + 1;
                last_frame_bytes = out_bytes;
                last_frame_beats = frame_beats;
                last_frame_marked = out_tuser;
                out_bytes = 0;
                frame_beats = 0;
            end else if (out_tuser) begin
                $fatal(1, "the error mark appeared before the last beat");
            end
        end
    end

    // Sends a frame of the given length, every beat carries its index, the error mark goes with every beat.
    task automatic send;
        input integer bytes;
        input mark;
        integer beat, beats, b;
        begin
            beats = (bytes + 63) / 64;
            for (beat = 0; beat < beats; beat = beat + 1) begin
                @(negedge clk);
                tdata = {480'b0, beat[31:0]};
                if (beat == 0) for (b = 0; b < 6; b = b + 1) tdata[(6 + b) * 8 +: 8] = source[(5 - b) * 8 +: 8];
                tlast = beat == beats - 1;
                for (b = 0; b < 64; b = b + 1) tkeep[b] = beat * 64 + b < bytes;
                tuser = mark;
                tvalid = 1'b1;
                @(posedge clk);
                while (!tready) @(posedge clk);
            end
            @(negedge clk);
            tvalid = 1'b0;
            tlast = 1'b0;
            tuser = 1'b0;
        end
    endtask

    task automatic expect_frame;
        input integer frames;
        input integer bytes;
        input integer beats;
        input marked;
        input integer cut;
        begin
            repeat (2) @(negedge clk);
            if (out_frames !== frames || last_frame_bytes !== bytes || last_frame_beats !== beats || last_frame_marked !== marked)
                $fatal(1, "frame %0d left with %0d bytes in %0d beats, mark %0d, expected %0d bytes in %0d beats, mark %0d",
                       out_frames, last_frame_bytes, last_frame_beats, last_frame_marked, bytes, beats, marked);
            if (oversize_count !== cut) $fatal(1, "%0d frames counted as cut, expected %0d", oversize_count, cut);
        end
    endtask

    task automatic expect_foreign;
        input integer count;
        begin
            repeat (2) @(negedge clk);
            if (foreign_count !== count) $fatal(1, "%0d frames counted with a foreign source, expected %0d", foreign_count, count);
        end
    endtask

    initial begin
        repeat (4) @(negedge clk);
        rst_n = 1'b1;
        repeat (2) @(negedge clk);

        // A frame of exactly the limit and a short frame pass unchanged.
        send(1000, 1'b0);
        expect_frame(1, 1000, 16, 1'b0, 0);
        send(60, 1'b0);
        expect_frame(2, 60, 1, 1'b0, 0);

        // The mark of the application reaches the last beat, a frame on the limit beat with one byte too many is cut.
        send(1500, 1'b1);
        expect_frame(3, 1000, 16, 1'b1, 1);
        send(1001, 1'b0);
        expect_frame(4, 1000, 16, 1'b1, 2);
        send(300, 1'b1);
        expect_frame(5, 300, 5, 1'b1, 2);

        // The next frame after a cut one starts cleanly.
        send(9000, 1'b0);
        expect_frame(6, 1000, 16, 1'b1, 3);
        send(64, 1'b0);
        expect_frame(7, 64, 1, 1'b0, 3);

        // The largest limit of the register cuts a longer frame there and passes a frame of its length.
        max_frame = LARGEST_LIMIT;
        repeat (2) @(negedge clk);
        send(LARGEST_LIMIT + 100, 1'b0);
        expect_frame(8, LARGEST_LIMIT, LARGEST_BEATS, 1'b1, 4);
        send(LARGEST_LIMIT, 1'b0);
        expect_frame(9, LARGEST_LIMIT, LARGEST_BEATS, 1'b0, 4);

        // A limit below one beat stops after one full beat.
        max_frame = 14'd0;
        repeat (2) @(negedge clk);
        send(200, 1'b0);
        expect_frame(10, 64, 1, 1'b1, 5);

        // A full FIFO holds the stream, nothing passes until it takes beats again.
        max_frame = 14'd9216;
        out_tready = 1'b0;
        repeat (2) @(negedge clk);
        fork
            send(200, 1'b0);
            begin
                repeat (10) @(negedge clk);
                if (out_beats !== 16 + 1 + 16 + 16 + 5 + 16 + 1 + LARGEST_BEATS + LARGEST_BEATS + 1 || tready !== 1'b0)
                    $fatal(1, "a beat passed while the FIFO was full");
                out_tready = 1'b1;
            end
        join
        expect_frame(11, 200, 4, 1'b0, 5);

        // Without an own address no frame counts, even with a zero source.
        expect_foreign(0);

        // Frames from the own address pass uncounted, which also checks the byte order.
        max_frame = 14'd1000;
        own_address = 48'h020000000102;
        source = 48'h020000000102;
        repeat (2) @(negedge clk);
        send(60, 1'b0);
        send(1000, 1'b0);
        expect_frame(13, 1000, 16, 1'b0, 5);
        expect_foreign(0);

        // A foreign source counts once per frame, also for the reversed own address, a long frame and a cut frame.
        source = 48'h020100000002;
        send(60, 1'b0);
        expect_foreign(1);
        send(1000, 1'b0);
        expect_foreign(2);
        send(1500, 1'b0);
        expect_frame(16, 1000, 16, 1'b1, 6);
        expect_foreign(3);

        // A frame after a cut one counts by its own source.
        source = 48'h020000000102;
        send(200, 1'b0);
        expect_frame(17, 200, 4, 1'b0, 6);
        expect_foreign(3);

        // Without an own address a foreign source counts nothing.
        own_address = 48'b0;
        source = 48'h020100000002;
        repeat (2) @(negedge clk);
        send(200, 1'b0);
        expect_frame(18, 200, 4, 1'b0, 6);
        expect_foreign(3);

        $display("PASS: EthernetFlow TX length guard");
        $finish;
    end

    initial begin
        #(CLK_PERIOD_NS * 100000.0);
        $fatal(1, "testbench timeout");
    end
endmodule

`default_nettype wire
