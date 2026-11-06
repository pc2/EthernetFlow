/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps

// Accumulates the MAC statistics and the frame counters, every counter lives in the clock domain
// of its source and the buses are carried over as snapshots.
// Word order of counters_rx from the lowest word, dropped frames, pause in flight maximum,
// received pause frames, then the receive statistics with 64 bit values as low and high word, then filtered frames.
// Word order of counters_tx, sent pause frames, then the transmit statistics.
module ethernet_flow_monitor(
    input wire        clk,
    input wire        rst,
    input wire        counter_reset,
    input wire        tx_tvalid,
    input wire        tx_tready,
    input wire        tx_tlast,
    input wire        rx_tvalid,
    input wire        rx_tready,
    input wire        rx_tlast,
    output reg [31:0] tx_frames,
    output reg [31:0] rx_frames,

    input wire        rx_clk,
    input wire        rx_rst,
    input wire        counter_reset_r,
    input wire        rx_dropped,
    input wire        rx_filtered,
    input wire        rx_written,
    input wire        fifo_rx_prog_full,
    input wire [2:0]  stat_rx_total_packets,
    input wire        stat_rx_total_good_packets,
    input wire [6:0]  stat_rx_total_bytes,
    input wire [13:0] stat_rx_total_good_bytes,
    input wire [2:0]  stat_rx_bad_fcs,
    input wire [2:0]  stat_rx_stomped_fcs,
    input wire [2:0]  stat_rx_undersize,
    input wire [2:0]  stat_rx_fragment,
    input wire        stat_rx_oversize,
    input wire        stat_rx_toolong,
    input wire        stat_rx_jabber,
    input wire [2:0]  stat_rx_packet_small,
    input wire        stat_rx_packet_large,
    input wire        stat_rx_pause,
    input wire        stat_rx_user_pause,
    input wire [2:0]  stat_rx_bad_code,
    output wire [23*32-1:0] counters_rx,

    input wire        tx_clk,
    input wire        tx_rst,
    input wire        counter_reset_t,
    input wire        stat_tx_total_packets,
    input wire        stat_tx_total_good_packets,
    input wire [5:0]  stat_tx_total_bytes,
    input wire [13:0] stat_tx_total_good_bytes,
    input wire        stat_tx_bad_fcs,
    input wire        stat_tx_pause,
    input wire        stat_tx_user_pause,
    input wire        stat_tx_frame_error,
    output wire [12*32-1:0] counters_tx
);

always @(posedge clk) begin
    if (rst || counter_reset) begin
        tx_frames <= 32'b0;
        rx_frames <= 32'b0;
    end else begin
        if (tx_tvalid && tx_tready && tx_tlast) begin
            tx_frames <= tx_frames + 1'b1;
        end
        if (rx_tvalid && rx_tready && rx_tlast) begin
            rx_frames <= rx_frames + 1'b1;
        end
    end
end

reg [31:0] rx_dropped_frames;
reg [31:0] rx_filtered_frames;
reg [31:0] pause_inflight;
reg [31:0] pause_inflight_max;
reg [31:0] rx_pause_frames;
reg [63:0] rx_packets;
reg [63:0] rx_good_packets;
reg [63:0] rx_bytes;
reg [63:0] rx_good_bytes;
reg [31:0] rx_bad_fcs;
reg [31:0] rx_stomped_fcs;
reg [31:0] rx_undersize;
reg [31:0] rx_fragment;
reg [31:0] rx_oversize;
reg [31:0] rx_toolong;
reg [31:0] rx_jabber;
reg [31:0] rx_small;
reg [31:0] rx_large;
reg [31:0] rx_user_pause;
reg [31:0] rx_bad_code;

// The beats that arrive while the FIFO is above its request threshold show the headroom a pause needs.
always @(posedge rx_clk) begin
    if (rx_rst || counter_reset_r) begin
        rx_dropped_frames <= 32'b0;
        rx_filtered_frames <= 32'b0;
        pause_inflight <= 32'b0;
        pause_inflight_max <= 32'b0;
        rx_pause_frames <= 32'b0;
        rx_packets <= 64'b0;
        rx_good_packets <= 64'b0;
        rx_bytes <= 64'b0;
        rx_good_bytes <= 64'b0;
        rx_bad_fcs <= 32'b0;
        rx_stomped_fcs <= 32'b0;
        rx_undersize <= 32'b0;
        rx_fragment <= 32'b0;
        rx_oversize <= 32'b0;
        rx_toolong <= 32'b0;
        rx_jabber <= 32'b0;
        rx_small <= 32'b0;
        rx_large <= 32'b0;
        rx_user_pause <= 32'b0;
        rx_bad_code <= 32'b0;
    end else begin
        if (rx_dropped) begin
            rx_dropped_frames <= rx_dropped_frames + 1'b1;
        end
        if (rx_filtered) begin
            rx_filtered_frames <= rx_filtered_frames + 1'b1;
        end
        if (!fifo_rx_prog_full) begin
            pause_inflight <= 32'b0;
            if (pause_inflight > pause_inflight_max) begin
                pause_inflight_max <= pause_inflight;
            end
        end else if (rx_written) begin
            pause_inflight <= pause_inflight + 1'b1;
        end
        rx_pause_frames <= rx_pause_frames + stat_rx_pause;
        rx_packets <= rx_packets + stat_rx_total_packets;
        rx_good_packets <= rx_good_packets + stat_rx_total_good_packets;
        rx_bytes <= rx_bytes + stat_rx_total_bytes;
        rx_good_bytes <= rx_good_bytes + stat_rx_total_good_bytes;
        rx_bad_fcs <= rx_bad_fcs + stat_rx_bad_fcs;
        rx_stomped_fcs <= rx_stomped_fcs + stat_rx_stomped_fcs;
        rx_undersize <= rx_undersize + stat_rx_undersize;
        rx_fragment <= rx_fragment + stat_rx_fragment;
        rx_oversize <= rx_oversize + stat_rx_oversize;
        rx_toolong <= rx_toolong + stat_rx_toolong;
        rx_jabber <= rx_jabber + stat_rx_jabber;
        rx_small <= rx_small + stat_rx_packet_small;
        rx_large <= rx_large + stat_rx_packet_large;
        rx_user_pause <= rx_user_pause + stat_rx_user_pause;
        rx_bad_code <= rx_bad_code + stat_rx_bad_code;
    end
end

assign counters_rx = {
    rx_filtered_frames,
    rx_bad_code,
    rx_user_pause,
    rx_large,
    rx_small,
    rx_jabber,
    rx_toolong,
    rx_oversize,
    rx_fragment,
    rx_undersize,
    rx_stomped_fcs,
    rx_bad_fcs,
    rx_good_bytes,
    rx_bytes,
    rx_good_packets,
    rx_packets,
    rx_pause_frames,
    pause_inflight_max,
    rx_dropped_frames
};

reg [31:0] tx_pause_frames;
reg [63:0] tx_packets;
reg [63:0] tx_good_packets;
reg [63:0] tx_bytes;
reg [63:0] tx_good_bytes;
reg [31:0] tx_bad_fcs;
reg [31:0] tx_user_pause;
reg [31:0] tx_frame_error;

always @(posedge tx_clk) begin
    if (tx_rst || counter_reset_t) begin
        tx_pause_frames <= 32'b0;
        tx_packets <= 64'b0;
        tx_good_packets <= 64'b0;
        tx_bytes <= 64'b0;
        tx_good_bytes <= 64'b0;
        tx_bad_fcs <= 32'b0;
        tx_user_pause <= 32'b0;
        tx_frame_error <= 32'b0;
    end else begin
        tx_pause_frames <= tx_pause_frames + stat_tx_pause;
        tx_packets <= tx_packets + stat_tx_total_packets;
        tx_good_packets <= tx_good_packets + stat_tx_total_good_packets;
        tx_bytes <= tx_bytes + stat_tx_total_bytes;
        tx_good_bytes <= tx_good_bytes + stat_tx_total_good_bytes;
        tx_bad_fcs <= tx_bad_fcs + stat_tx_bad_fcs;
        tx_user_pause <= tx_user_pause + stat_tx_user_pause;
        tx_frame_error <= tx_frame_error + stat_tx_frame_error;
    end
end

assign counters_tx = {
    tx_frame_error,
    tx_user_pause,
    tx_bad_fcs,
    tx_good_bytes,
    tx_bytes,
    tx_good_packets,
    tx_packets,
    tx_pause_frames
};

endmodule
`default_nettype wire
