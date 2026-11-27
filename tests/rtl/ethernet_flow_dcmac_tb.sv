/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps

module ethernet_flow_dcmac_tb;
    reg passed = 0;
    localparam integer FRAMES = 1024;
    reg clk = 0;
    reg rst_n = 0;
    reg start_traffic = 0;
    always #1.28 clk = ~clk;

    integer lengths [0:FRAMES-1];
    reg marked [0:FRAMES-1];

    function automatic [7:0] payload(input integer frame, input integer offset);
        payload = (frame * 37 + offset * 13) ^ (offset >> 8);
    endfunction

    reg [511:0] rx_seg_data = 0;
    reg [3:0] rx_seg_ena = 0;
    reg [3:0] rx_seg_eop = 0;
    reg [3:0] rx_seg_err = 0;
    reg [15:0] rx_seg_mty = 0;
    reg rx_seg_valid = 0;
    wire [1023:0] rx_data;
    wire [127:0] rx_keep;
    wire rx_last;
    wire rx_user;
    wire rx_valid;

    ethernet_flow_dcmac_rx rx (
        .clk(clk), .rst_n(rst_n),
        .seg_data(rx_seg_data), .seg_ena(rx_seg_ena), .seg_eop(rx_seg_eop),
        .seg_err(rx_seg_err), .seg_mty(rx_seg_mty), .seg_valid(rx_seg_valid),
        .m_axis_tdata(rx_data), .m_axis_tkeep(rx_keep), .m_axis_tlast(rx_last),
        .m_axis_tuser(rx_user), .m_axis_tvalid(rx_valid)
    );

    reg [1023:0] tx_data = 0;
    reg [127:0] tx_keep = 0;
    reg tx_last = 0;
    reg tx_user = 0;
    reg tx_valid = 0;
    wire tx_ready;
    reg pause_requested = 0;
    wire paused;
    wire [511:0] tx_seg_data;
    wire [3:0] tx_seg_ena;
    wire [3:0] tx_seg_sop;
    wire [3:0] tx_seg_eop;
    wire [3:0] tx_seg_err;
    wire [15:0] tx_seg_mty;
    wire tx_seg_valid;
    reg tx_seg_ready = 0;

    ethernet_flow_dcmac_tx tx (
        .clk(clk), .rst_n(rst_n),
        .s_axis_tdata(tx_data), .s_axis_tkeep(tx_keep), .s_axis_tlast(tx_last),
        .s_axis_tuser(tx_user), .s_axis_tvalid(tx_valid), .s_axis_tready(tx_ready),
        .pause_requested(pause_requested), .paused(paused),
        .seg_data(tx_seg_data), .seg_ena(tx_seg_ena), .seg_sop(tx_seg_sop),
        .seg_eop(tx_seg_eop), .seg_err(tx_seg_err), .seg_mty(tx_seg_mty),
        .seg_valid(tx_seg_valid), .seg_ready(tx_seg_ready)
    );

    integer rx_frames = 0;
    integer rx_offset = 0;
    integer rx_high_water = 0;
    reg [3:0] rx_end_seen = 0;
    reg [3:0] rx_start_seen = 0;
    reg [15:0] rx_mty_seen = 0;
    integer tx_frames = 0;
    integer tx_offset = 0;
    integer tx_frame_segments = 0;
    reg tx_in_frame = 0;
    reg [3:0] tx_end_seen = 0;
    reg [3:0] tx_start_seen = 0;
    reg [15:0] tx_mty_seen = 0;
    reg [543:0] held_tx;
    reg stalled = 0;
    reg pause_seen = 0;
    integer pause_count = 0;

    always @(posedge clk) begin : check_packets
        integer bytes;
        integer segment_bytes;
        integer start_count;
        integer end_count;
        reg disabled;
        if (rst_n && start_traffic) begin
            if (rx.next_count > 11) $fatal(1, "RX exceeded its segment storage");
            if (rx.count > rx_high_water) rx_high_water = rx.count;
            if (rx_valid) begin
                if (rx_frames == FRAMES) $fatal(1, "RX produced an extra frame");
                bytes = lengths[rx_frames] - rx_offset;
                if (bytes > 128) bytes = 128;
                for (integer b = 0; b < 128; b = b + 1) begin
                    if (rx_keep[b] !== (b < bytes)) $fatal(1, "RX keep mismatch");
                    if (b < bytes && rx_data[b*8 +: 8] !== payload(rx_frames, rx_offset + b))
                        $fatal(1, "RX payload mismatch in frame %0d at byte %0d", rx_frames, rx_offset + b);
                end
                if (rx_last !== (rx_offset + bytes == lengths[rx_frames])) $fatal(1, "RX boundary mismatch");
                if (rx_user !== (rx_last && marked[rx_frames])) $fatal(1, "RX error mismatch");
                rx_offset = rx_offset + bytes;
                if (rx_last) begin
                    rx_frames = rx_frames + 1;
                    rx_offset = 0;
                end
            end

            if (stalled && (!tx_seg_valid || {tx_seg_data, tx_seg_ena, tx_seg_sop, tx_seg_eop, tx_seg_err, tx_seg_mty} !== held_tx))
                $fatal(1, "TX changed a stalled transfer");
            stalled = tx_seg_valid && !tx_seg_ready;
            held_tx = {tx_seg_data, tx_seg_ena, tx_seg_sop, tx_seg_eop, tx_seg_err, tx_seg_mty};
            if (tx_in_frame && !tx_seg_valid) $fatal(1, "TX inserted a gap inside a frame");
            if (paused && (tx_in_frame || tx_seg_valid)) $fatal(1, "TX acknowledged pause before draining");
            if (paused && !pause_seen) pause_count = pause_count + 1;
            pause_seen = paused;
            if (tx_seg_valid && tx_seg_ready) begin
                disabled = 0;
                start_count = 0;
                end_count = 0;
                if (tx_seg_ena == 0) $fatal(1, "TX offered an empty transfer");
                for (integer n = 0; n < 4; n = n + 1) begin
                    if (tx_seg_ena[n]) begin
                        if (disabled) $fatal(1, "TX inserted a disabled segment gap");
                        if (tx_frames == FRAMES) $fatal(1, "TX produced an extra frame");
                        if (tx_seg_sop[n] !== !tx_in_frame) $fatal(1, "TX start mismatch");
                        if (!tx_in_frame) begin
                            if (n != 0) $fatal(1, "TX did not start a frame in segment zero");
                            tx_start_seen[n] = 1;
                            start_count = start_count + 1;
                        end
                        tx_in_frame = 1;
                        tx_frame_segments = tx_frame_segments + 1;
                        segment_bytes = lengths[tx_frames] - tx_offset;
                        if (segment_bytes > 16) segment_bytes = 16;
                        for (integer b = 0; b < segment_bytes; b = b + 1)
                            if (tx_seg_data[n*128+b*8 +: 8] !== payload(tx_frames, tx_offset + b))
                                $fatal(1, "TX payload mismatch in frame %0d at byte %0d", tx_frames, tx_offset + b);
                        tx_offset = tx_offset + segment_bytes;
                        if (tx_seg_eop[n] !== (tx_offset == lengths[tx_frames])) $fatal(1, "TX end mismatch");
                        if (tx_seg_err[n] !== (tx_seg_eop[n] && marked[tx_frames])) $fatal(1, "TX error mismatch");
                        if (tx_seg_mty[n*4 +: 4] !== (16 - segment_bytes)) $fatal(1, "TX empty byte mismatch");
                        if (tx_seg_eop[n]) begin
                            if (tx_frame_segments < 4) $fatal(1, "TX emitted fewer than four frame segments");
                            tx_end_seen[n] = 1;
                            tx_mty_seen[tx_seg_mty[n*4 +: 4]] = 1;
                            end_count = end_count + 1;
                            tx_in_frame = 0;
                            tx_frame_segments = 0;
                            tx_offset = 0;
                            tx_frames = tx_frames + 1;
                        end
                    end else begin
                        disabled = 1;
                        if (tx_in_frame) $fatal(1, "TX disabled a segment inside a frame");
                        if (tx_seg_sop[n] || tx_seg_eop[n] || tx_seg_err[n]) $fatal(1, "TX marked a disabled segment");
                    end
                end
                if (start_count > 1 || end_count > 1) $fatal(1, "TX exceeded one boundary per cycle");
            end
        end
    end

    initial begin : drive_receive
        integer frame;
        integer offset;
        integer cycle;
        integer bytes;
        reg stop_cycle;
        frame = 0;
        offset = 0;
        cycle = 0;
        wait (start_traffic);
        while (frame < FRAMES) begin
            @(negedge clk);
            rx_seg_data = '1;
            rx_seg_ena = 0;
            rx_seg_eop = 0;
            rx_seg_err = 0;
            rx_seg_mty = 0;
            rx_seg_valid = 0;
            stop_cycle = cycle > 256 && (cycle % 17 == 0 || cycle % 17 == 1);
            for (integer n = 0; n < 4; n = n + 1) begin
                if (frame < FRAMES && !stop_cycle) begin
                    rx_seg_valid = 1;
                    rx_seg_ena[n] = 1;
                    if (offset == 0) rx_start_seen[n] = 1;
                    bytes = lengths[frame] - offset;
                    if (bytes > 16) bytes = 16;
                    for (integer b = 0; b < bytes; b = b + 1)
                        rx_seg_data[n*128+b*8 +: 8] = payload(frame, offset + b);
                    offset = offset + bytes;
                    if (offset == lengths[frame]) begin
                        rx_seg_eop[n] = 1;
                        rx_seg_err[n] = marked[frame];
                        rx_seg_mty[n*4 +: 4] = 16 - bytes;
                        rx_end_seen[n] = 1;
                        rx_mty_seen[16-bytes] = 1;
                        frame = frame + 1;
                        offset = 0;
                        stop_cycle = cycle > 256 && frame % 7 == 0;
                    end
                end
            end
            cycle = cycle + 1;
        end
        @(negedge clk);
        rx_seg_valid = 0;
        rx_seg_ena = 0;
    end

    initial begin : drive_transmit
        wait (start_traffic);
        for (integer frame = 0; frame < FRAMES; frame = frame + 1) begin
            for (integer offset = 0; offset < lengths[frame]; offset = offset + 128) begin
                @(negedge clk);
                for (integer b = 0; b < 128; b = b + 1) begin
                    tx_data[b*8 +: 8] = payload(frame, offset + b);
                    tx_keep[b] = offset + b < lengths[frame];
                end
                tx_last = offset + 128 >= lengths[frame];
                tx_user = tx_last && marked[frame];
                tx_valid = 1;
                @(posedge clk);
                while (!tx_ready) @(posedge clk);
            end
            if (frame > 128 && frame % 11 == 0) begin
                @(negedge clk);
                tx_valid = 0;
                repeat (3) @(posedge clk);
            end
        end
        @(negedge clk);
        tx_valid = 0;
    end

    initial begin : drive_stalls_and_pause
        integer cycle;
        integer pause_cycles;
        cycle = 0;
        pause_cycles = 0;
        wait (start_traffic);
        while (tx_frames < FRAMES) begin
            @(negedge clk);
            tx_seg_ready = cycle < 256 || (cycle % 31 < 19);
            if (cycle >= 256 && cycle % 211 == 0) pause_requested = 1;
            if (paused) begin
                pause_cycles = pause_cycles + 1;
                if (pause_cycles == 9) begin
                    pause_requested = 0;
                    pause_cycles = 0;
                end
            end
            cycle = cycle + 1;
        end
        tx_seg_ready = 1;
        pause_requested = 0;
    end

    initial begin
        for (integer f = 0; f < FRAMES; f = f + 1) begin
            if (f < 128) lengths[f] = 60 + f;
            else if (f % 17 == 0) lengths[f] = 9600;
            else if (f % 7 == 0) lengths[f] = 9000;
            else lengths[f] = 60 + ((f * 199) % 1441);
            marked[f] = f % 13 == 0;
        end
        repeat (8) @(negedge clk);
        rst_n = 1;
        rx_seg_valid = 1;
        rx_seg_ena = 15;
        tx_valid = 1;
        tx_keep = '1;
        @(negedge clk);
        rx_seg_valid = 0;
        tx_valid = 0;
        repeat (2) @(negedge clk);
        rst_n = 0;
        repeat (2) @(negedge clk);
        if (rx.count != 0 || tx.count != 0 || rx_valid || tx_seg_valid)
            $fatal(1, "Reset did not discard partial frames");
        rst_n = 1;
        start_traffic = 1;
        wait (rx_frames == FRAMES && tx_frames == FRAMES);
        repeat (10) @(negedge clk);
        if (rx_high_water != 11) $fatal(1, "RX did not exercise the maximum segment backlog");
        if (rx_start_seen != 15 || rx_end_seen != 15 || rx_mty_seen != 65535)
            $fatal(1, "RX did not exercise every boundary position and empty byte count");
        if (tx_start_seen != 1 || tx_end_seen != 15 || tx_mty_seen != 65535)
            $fatal(1, "TX did not exercise aligned starts and every end position and empty byte count");
        if (pause_count < 10) $fatal(1, "TX did not exercise repeated pause and resume");
        passed = 1;
        $display("PASS: DCMAC segment framing, gaps, stalls and pause for %0d frames in each direction", FRAMES);
        $display("RX segment high water %0d, TX pause acknowledgements %0d", rx_high_water, pause_count);
        $finish;
    end

    initial begin
        #1000000;
        $fatal(1, "testbench timeout");
    end
endmodule

`default_nettype wire
