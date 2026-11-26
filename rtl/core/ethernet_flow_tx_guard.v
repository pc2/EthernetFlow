/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps

// Limits the transmitted frames to max_frame bytes, the length without the frame check sequence.
// A longer frame ends at the limit with the error mark, so the MAC sends it with a bad frame check sequence and every receiver discards or marks it.
// The rest of such a frame is dropped up to its last beat.
// The error mark of the application passes through to the MAC at the last beat.
// A limit below 64 bytes counts as 64 bytes.
// The build keeps the TX FIFO at twice the largest limit of the register at least, so it never starts a frame before the last beat arrived.
// A frame whose source is not the own address raises foreign_source for one cycle two cycles after its first beat, while an own address is set.
// The padding in front of the guard zeroes the missing bytes of a short frame, so its source compares like on the wire.
module ethernet_flow_tx_guard #(
    parameter integer DATA_WIDTH = 512
)(
    input wire          clk,
    input wire          rst_n,
    input wire  [13:0]  max_frame,
    input wire  [47:0]  own_address,
    input wire  [DATA_WIDTH-1:0] s_axis_tdata,
    input wire  [DATA_WIDTH/8-1:0] s_axis_tkeep,
    input wire          s_axis_tlast,
    input wire          s_axis_tuser,
    input wire          s_axis_tvalid,
    output wire         s_axis_tready,
    output wire [DATA_WIDTH-1:0] m_axis_tdata,
    output reg  [DATA_WIDTH/8-1:0] m_axis_tkeep,
    output reg          m_axis_tlast,
    output reg          m_axis_tuser,
    output wire         m_axis_tvalid,
    input wire          m_axis_tready,
    output reg          oversize,
    output reg          foreign_source
);

localparam integer BEAT_WIDTH = 14;
localparam integer KEEP_WIDTH = DATA_WIDTH / 8;
localparam integer KEEP_SHIFT = $clog2(KEEP_WIDTH);

// The limit in beats and the valid bytes of the beat at the limit, registered because the host changes them only between frames.
reg [BEAT_WIDTH-1:0] limit_beats;
reg [KEEP_WIDTH-1:0] limit_keep;
wire [13:0] frame_limit = max_frame < 14'd64 ? 14'd64 : max_frame;
wire [14:0] frame_end = {1'b0, frame_limit} + KEEP_WIDTH - 1;
wire [14:0] frame_beats = frame_end >> KEEP_SHIFT;
wire [KEEP_SHIFT:0] frame_tail = frame_limit[KEEP_SHIFT-1:0] == 0 ? KEEP_WIDTH : {1'b0, frame_limit[KEEP_SHIFT-1:0]};
integer i;

always @(posedge clk) begin
    limit_beats <= frame_beats;
    for (i = 0; i < KEEP_WIDTH; i = i + 1) begin
        limit_keep[i] <= i < frame_tail;
    end
end

reg [BEAT_WIDTH-1:0] beat;
reg                  discard;

wire at_limit = beat == limit_beats - 1'b1;
wire over = at_limit && (!s_axis_tlast || |(s_axis_tkeep & ~limit_keep));

assign m_axis_tdata = s_axis_tdata;
assign m_axis_tvalid = s_axis_tvalid && !discard;
assign s_axis_tready = discard || m_axis_tready;

always @(*) begin
    m_axis_tkeep = over ? s_axis_tkeep & limit_keep : s_axis_tkeep;
    m_axis_tlast = s_axis_tlast || at_limit;
    m_axis_tuser = (s_axis_tlast && s_axis_tuser) || over;
end

always @(posedge clk) begin
    oversize <= 1'b0;
    if (!rst_n) begin
        beat <= 0;
        discard <= 1'b0;
    end else if (s_axis_tvalid && s_axis_tready) begin
        if (discard) begin
            discard <= !s_axis_tlast;
        end else begin
            beat <= m_axis_tlast ? 0 : beat + 1'b1;
            discard <= over && !s_axis_tlast;
            oversize <= over;
        end
    end
end

// The source of a first beat is registered and compared in the next cycle, which keeps the comparison off the stream path.
// Byte 6 of the frame is the first byte of the source and the most significant byte of an address.
reg        source_valid;
reg [47:0] source;
reg        own_address_set;
integer    b;

always @(posedge clk) begin
    source_valid <= 1'b0;
    foreign_source <= 1'b0;
    own_address_set <= own_address != 48'b0;
    if (!rst_n) begin
        source <= 48'b0;
    end else begin
        if (s_axis_tvalid && s_axis_tready && !discard && beat == 0) begin
            source_valid <= 1'b1;
            for (b = 0; b < 6; b = b + 1) begin
                source[(5 - b) * 8 +: 8] <= s_axis_tdata[(6 + b) * 8 +: 8];
            end
        end
        foreign_source <= source_valid && own_address_set && source != own_address;
    end
end

endmodule
`default_nettype wire
