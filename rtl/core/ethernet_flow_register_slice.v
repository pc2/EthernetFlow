/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps

// Registers a stream in both directions, so every path through it starts or ends at a register.
// A second register takes the beat that arrives while the output stalls, so the stream keeps one beat per cycle.
// The input takes nothing while in reset and in the cycle after it.
module ethernet_flow_register_slice #(
    parameter integer WIDTH = 578
)(
    input wire              clk,
    input wire              rst_n,
    input wire  [WIDTH-1:0] s_data,
    input wire              s_valid,
    output reg              s_ready,
    output reg  [WIDTH-1:0] m_data,
    output reg              m_valid,
    input wire              m_ready
);

reg [WIDTH-1:0] skid_data;
reg             skid_valid;

wire advance = m_ready || !m_valid;

always @(posedge clk) begin
    if (!rst_n) begin
        s_ready <= 1'b0;
        m_valid <= 1'b0;
        skid_valid <= 1'b0;
    end else if (advance) begin
        m_valid <= skid_valid || (s_valid && s_ready);
        skid_valid <= 1'b0;
        s_ready <= 1'b1;
    end else if (s_valid && s_ready) begin
        skid_valid <= 1'b1;
        s_ready <= 1'b0;
    end
end

// The output takes the waiting beat before the input, the waiting register follows the input while it is free.
always @(posedge clk) begin
    if (advance) begin
        m_data <= skid_valid ? skid_data : s_data;
    end
    if (s_ready) begin
        skid_data <= s_data;
    end
end

endmodule
`default_nettype wire
