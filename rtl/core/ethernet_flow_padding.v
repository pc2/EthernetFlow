/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps

// The MAC requires at least 60 bytes per frame before the frame check sequence.
// A shorter frame is a single beat, it is extended with zero bytes to the configured length.
module ethernet_flow_padding #(
    parameter integer PADDING_MODE = 1  // 0 unchanged, 1 pad to 60 bytes, 2 pad to 64 bytes
)(
    input wire          clk,
    input wire          rst_n,
    input wire  [511:0] s_axis_tdata,
    input wire  [63:0]  s_axis_tkeep,
    input wire          s_axis_tlast,
    input wire          s_axis_tvalid,
    output wire         s_axis_tready,
    output reg  [511:0] m_axis_tdata,
    output reg  [63:0]  m_axis_tkeep,
    output wire         m_axis_tlast,
    output wire         m_axis_tvalid,
    input wire          m_axis_tready
);

localparam integer PAD_BYTES = PADDING_MODE == 2 ? 64 : 60;

reg first_beat;
integer i;

always @(posedge clk) begin
    if (!rst_n) begin
        first_beat <= 1'b1;
    end else if (s_axis_tvalid && s_axis_tready) begin
        first_beat <= s_axis_tlast;
    end
end

wire short_frame = PADDING_MODE != 0 && first_beat && s_axis_tlast && !s_axis_tkeep[PAD_BYTES-1];

always @(*) begin
    m_axis_tdata = s_axis_tdata;
    m_axis_tkeep = s_axis_tkeep;
    if (short_frame) begin
        for (i = 0; i < 64; i = i + 1) begin
            if (!s_axis_tkeep[i]) begin
                m_axis_tdata[i*8 +: 8] = 8'h00;
            end
            m_axis_tkeep[i] = i < PAD_BYTES;
        end
    end
end

assign s_axis_tready = m_axis_tready;
assign m_axis_tvalid = s_axis_tvalid;
assign m_axis_tlast = s_axis_tlast;

endmodule
`default_nettype wire
