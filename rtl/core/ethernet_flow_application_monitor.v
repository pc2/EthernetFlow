/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps

// Counters observe accepted application frames and remain in the application clock domain.
// The low words contain TX frames, RX frames and TX wait cycles, followed by occupancy and error counts.
module ethernet_flow_application_monitor (
    input wire clk, rst_n, clear,
    input wire tx_valid, tx_ready, tx_last,
    input wire rx_valid, rx_ready, rx_last, rx_user,
    input wire tx_oversize, tx_foreign_source,
    input wire [31:0] tx_fifo_count,
    output wire [319:0] counters
);
    reg [63:0] tx_frames, rx_frames, tx_wait;
    reg [31:0] tx_high, oversize, rx_errors, foreign_source;
    assign counters = {foreign_source, rx_errors, oversize, tx_high, tx_wait, rx_frames, tx_frames};

    always @(posedge clk) begin
        if (!rst_n || clear) begin
            tx_frames <= 0;
            rx_frames <= 0;
            tx_wait <= 0;
            tx_high <= 0;
            oversize <= 0;
            rx_errors <= 0;
            foreign_source <= 0;
        end else begin
            if (tx_valid && tx_ready && tx_last) tx_frames <= tx_frames + 1'b1;
            if (rx_valid && rx_ready && rx_last) rx_frames <= rx_frames + 1'b1;
            if (tx_valid && !tx_ready) tx_wait <= tx_wait + 1'b1;
            if (tx_fifo_count > tx_high) tx_high <= tx_fifo_count;
            if (tx_oversize) oversize <= oversize + 1'b1;
            if (rx_valid && rx_ready && rx_last && rx_user) rx_errors <= rx_errors + 1'b1;
            if (tx_foreign_source) foreign_source <= foreign_source + 1'b1;
        end
    end
endmodule

`default_nettype wire
