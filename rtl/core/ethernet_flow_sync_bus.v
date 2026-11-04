/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps

// Carries a bus of counters into another clock domain as one consistent snapshot.
// A snapshot is taken whenever the previous one has been delivered.
module ethernet_flow_sync_bus #(
    parameter integer WIDTH = 32
)(
    input wire              src_clk,
    input wire  [WIDTH-1:0] src_in,
    input wire              dest_clk,
    output reg  [WIDTH-1:0] dest_out
);

reg              src_send = 1'b0;
reg  [WIDTH-1:0] src_data = {WIDTH{1'b0}};
wire             src_rcv;
wire             dest_req;
wire [WIDTH-1:0] dest_data;

initial dest_out = {WIDTH{1'b0}};

xpm_cdc_handshake #(
    .DEST_EXT_HSK   (0),
    .DEST_SYNC_FF   (4),
    .INIT_SYNC_FF   (1),
    .SIM_ASSERT_CHK (0),
    .SRC_SYNC_FF    (4),
    .WIDTH          (WIDTH)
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
        src_data <= src_in;
        src_send <= 1'b1;
    end else if (src_send && src_rcv) begin
        src_send <= 1'b0;
    end
end

always @(posedge dest_clk) begin
    if (dest_req) begin
        dest_out <= dest_data;
    end
end

endmodule
`default_nettype wire
