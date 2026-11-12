/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps

// Carries a bus of counters into another clock domain as consistent snapshots.
// The handshake synchronizer takes at most 1024 bits, so every part of 32 words crosses as its own snapshot,
// a 64 bit counter must sit within one part.
// A snapshot is taken whenever the previous one of its part has been delivered.
module ethernet_flow_sync_bus #(
    parameter integer WIDTH = 32
)(
    input wire              src_clk,
    input wire  [WIDTH-1:0] src_in,
    input wire              dest_clk,
    output wire [WIDTH-1:0] dest_out
);

localparam integer PART = 1024;
localparam integer PARTS = (WIDTH + PART - 1) / PART;

genvar part;
generate
    for (part = 0; part < PARTS; part = part + 1) begin : snapshot
        localparam integer FIRST = part * PART;
        localparam integer BITS = WIDTH - FIRST < PART ? WIDTH - FIRST : PART;

        reg             src_send = 1'b0;
        reg  [BITS-1:0] src_data = {BITS{1'b0}};
        reg  [BITS-1:0] dest_data_q = {BITS{1'b0}};
        wire            src_rcv;
        wire            dest_req;
        wire [BITS-1:0] dest_data;

        xpm_cdc_handshake #(
            .DEST_EXT_HSK   (0),
            .DEST_SYNC_FF   (4),
            .INIT_SYNC_FF   (1),
            .SIM_ASSERT_CHK (0),
            .SRC_SYNC_FF    (4),
            .WIDTH          (BITS)
        ) handshake (
            .src_clk    (src_clk),
            .src_in     (src_data),
            .src_send   (src_send),
            .src_rcv    (src_rcv),
            .dest_clk   (dest_clk),
            .dest_out   (dest_data),
            .dest_req   (dest_req),
            .dest_ack   (1'b0)
        );

        // The data must stay stable while the request is pending.
        always @(posedge src_clk) begin
            if (!src_send && !src_rcv) begin
                src_data <= src_in[FIRST +: BITS];
                src_send <= 1'b1;
            end else if (src_send && src_rcv) begin
                src_send <= 1'b0;
            end
        end

        always @(posedge dest_clk) begin
            if (dest_req) begin
                dest_data_q <= dest_data;
            end
        end

        assign dest_out[FIRST +: BITS] = dest_data_q;
    end
endgenerate

endmodule
`default_nettype wire
