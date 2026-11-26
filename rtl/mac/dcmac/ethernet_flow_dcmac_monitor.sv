/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps

// The application and MAC counters retain their source clocks and cross as coherent snapshots.
// Payload byte counts exclude the FCS and disabled bytes in final segments.
module ethernet_flow_dcmac_monitor (
    input wire ap_clk, ap_rst_n, clear,
    input wire tx_valid, tx_ready, tx_last,
    input wire rx_valid, rx_ready, rx_last, rx_user,
    input wire tx_oversize, tx_foreign_source,
    input wire [31:0] tx_fifo_count,
    output wire [319:0] counters_app,
    input wire mac_clk, mac_rst_n, clear_mac,
    input wire tx_seg_valid,
    input wire [3:0] tx_seg_ena, tx_seg_eop,
    input wire [15:0] tx_seg_mty,
    input wire rx_seg_valid,
    input wire [3:0] rx_seg_ena, rx_seg_eop,
    input wire [15:0] rx_seg_mty,
    input wire rx_dropped, rx_filtered, rx_cut, rx_written,
    input wire [31:0] rx_fifo_count,
    input wire pause_requested,
    input wire [31:0] pause_requests,
    input wire tx_paused,
    output wire [607:0] counters_mac
);
    ethernet_flow_application_monitor application_monitor (
        .clk(ap_clk), .rst_n(ap_rst_n), .clear(clear),
        .tx_valid(tx_valid), .tx_ready(tx_ready), .tx_last(tx_last),
        .rx_valid(rx_valid), .rx_ready(rx_ready), .rx_last(rx_last), .rx_user(rx_user),
        .tx_oversize(tx_oversize), .tx_foreign_source(tx_foreign_source),
        .tx_fifo_count(tx_fifo_count), .counters(counters_app)
    );

    reg [63:0] mac_tx_frames, mac_rx_frames, dropped, filtered, paused_cycles, tx_bytes, rx_bytes;
    reg [31:0] cut, rx_high, pauses, inflight, inflight_max;
    reg was_paused;
    reg tx_valid_q, rx_valid_q;
    reg [3:0] tx_ena_q, tx_eop_q, rx_ena_q, rx_eop_q;
    reg [15:0] tx_mty_q, rx_mty_q;
    reg [6:0] tx_byte_increment, rx_byte_increment;
    reg tx_frame_increment, rx_frame_increment;
    reg [6:0] tx_byte_sum, rx_byte_sum;
    always @* begin
        tx_byte_sum = 0;
        rx_byte_sum = 0;
        for (integer n = 0; n < 4; n = n + 1) begin
            if (tx_valid_q && tx_ena_q[n])
                tx_byte_sum = tx_byte_sum + 16 - (tx_eop_q[n] ? tx_mty_q[n*4 +: 4] : 0);
            if (rx_valid_q && rx_ena_q[n])
                rx_byte_sum = rx_byte_sum + 16 - (rx_eop_q[n] ? rx_mty_q[n*4 +: 4] : 0);
        end
    end
    assign counters_mac = {rx_bytes, tx_bytes, inflight_max, paused_cycles, pauses, pause_requests,
        rx_high, cut, filtered, dropped, mac_rx_frames, mac_tx_frames};
    always @(posedge mac_clk) begin
        if (!mac_rst_n || clear_mac) begin
            tx_valid_q <= 0;
            rx_valid_q <= 0;
            tx_ena_q <= 0;
            tx_eop_q <= 0;
            tx_mty_q <= 0;
            rx_ena_q <= 0;
            rx_eop_q <= 0;
            rx_mty_q <= 0;
            tx_byte_increment <= 0;
            rx_byte_increment <= 0;
            tx_frame_increment <= 0;
            rx_frame_increment <= 0;
            mac_tx_frames <= 0;
            mac_rx_frames <= 0;
            dropped <= 0;
            filtered <= 0;
            paused_cycles <= 0;
            tx_bytes <= 0;
            rx_bytes <= 0;
            cut <= 0;
            rx_high <= 0;
            pauses <= 0;
            was_paused <= 0;
            inflight <= 0;
            inflight_max <= 0;
        end else begin
            // Accepted transfers cross a register before byte arithmetic, including the DCMAC ready decision.
            tx_valid_q <= tx_seg_valid;
            rx_valid_q <= rx_seg_valid;
            tx_ena_q <= tx_seg_ena;
            tx_eop_q <= tx_seg_eop;
            tx_mty_q <= tx_seg_mty;
            rx_ena_q <= rx_seg_ena;
            rx_eop_q <= rx_seg_eop;
            rx_mty_q <= rx_seg_mty;
            tx_byte_increment <= tx_byte_sum;
            rx_byte_increment <= rx_byte_sum;
            tx_frame_increment <= tx_valid_q && |(tx_eop_q & tx_ena_q);
            rx_frame_increment <= rx_valid_q && |(rx_eop_q & rx_ena_q);
            mac_tx_frames <= mac_tx_frames + tx_frame_increment;
            mac_rx_frames <= mac_rx_frames + rx_frame_increment;
            tx_bytes <= tx_bytes + tx_byte_increment;
            rx_bytes <= rx_bytes + rx_byte_increment;
            if (rx_dropped) dropped <= dropped + 1'b1;
            if (rx_filtered) filtered <= filtered + 1'b1;
            if (rx_cut) cut <= cut + 1'b1;
            if (rx_fifo_count > rx_high) rx_high <= rx_fifo_count;
            was_paused <= tx_paused;
            if (tx_paused) paused_cycles <= paused_cycles + 1'b1;
            if (tx_paused && !was_paused) pauses <= pauses + 1'b1;
            if (!pause_requested) inflight <= 0;
            else if (rx_written) inflight <= inflight + 1'b1;
            if (inflight > inflight_max) inflight_max <= inflight;
        end
    end
endmodule

`default_nettype wire
