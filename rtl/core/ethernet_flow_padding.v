/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps

// Only the last beat of a frame carries its tkeep, every other beat leaves whole whatever its tkeep says.
// Ethernet requires at least 60 bytes per frame before the frame check sequence and the MAC does not pad.
// A shorter frame is a single beat, it is extended with zero bytes to 60 bytes.
module ethernet_flow_padding #(
    parameter integer DATA_WIDTH = 512
)(
    input wire          clk,
    input wire          rst_n,
    input wire  [DATA_WIDTH-1:0] s_axis_tdata,
    input wire  [DATA_WIDTH/8-1:0] s_axis_tkeep,
    input wire          s_axis_tlast,
    input wire          s_axis_tvalid,
    output wire         s_axis_tready,
    output reg  [DATA_WIDTH-1:0] m_axis_tdata,
    output reg  [DATA_WIDTH/8-1:0] m_axis_tkeep,
    output wire         m_axis_tlast,
    output wire         m_axis_tvalid,
    input wire          m_axis_tready
);

localparam integer PAD_BYTES = 60;
localparam integer KEEP_WIDTH = DATA_WIDTH / 8;

reg first_beat;
integer i;

always @(posedge clk) begin
    if (!rst_n) begin
        first_beat <= 1'b1;
    end else if (s_axis_tvalid && s_axis_tready) begin
        first_beat <= s_axis_tlast;
    end
end

wire short_frame = first_beat && s_axis_tlast && !s_axis_tkeep[PAD_BYTES-1];

always @(*) begin
    m_axis_tdata = s_axis_tdata;
    m_axis_tkeep = s_axis_tlast ? s_axis_tkeep : {KEEP_WIDTH{1'b1}};
    if (short_frame) begin
        for (i = 0; i < KEEP_WIDTH; i = i + 1) begin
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
