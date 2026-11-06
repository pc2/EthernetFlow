/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps

// Flow control in the transmit clock domain.
// A received pause closes the gate between the TX FIFO and the MAC at the next frame boundary,
// the MAC must see every frame without interruption.
// The RX FIFO thresholds raise and release a pause request, the MAC sends the pause frames
// and repeats them until the request is released.
// The request is a global pause, or with pfc set a priority flow control pause of pfc_priority.
// Every request bit has to hold its level for at least 16 cycles.
module ethernet_flow_pause(
    input wire        clk,
    input wire        rst,
    input wire        tx_pause_enable,
    input wire        rx_pause_enable,
    input wire        pfc,
    input wire  [2:0] pfc_priority,
    input wire        fifo_rx_prog_full,
    input wire        fifo_rx_prog_empty,
    input wire  [8:0] stat_rx_pause_req,
    input wire        tx_enabled,

    input wire        s_tvalid,
    output wire       s_tready,
    input wire        s_tlast,
    output wire       m_tvalid,
    input wire        m_tready,

    output reg  [8:0] ctl_tx_pause_req,
    output wire [8:0] ctl_tx_pause_enable,
    output wire       pause_requested,
    output reg        tx_paused,

    input wire        counter_reset,
    output reg [31:0] pause_request_count,
    output reg [31:0] tx_paused_count,
    output reg [31:0] tx_paused_cycles
);

reg       in_frame;
reg       requested;
reg [4:0] hold;
reg [8:0] class_mask;

// The RX FIFO reports both thresholds while it is in reset, which never happens in operation, so that state requests nothing.
wire hold_done = hold[4];
wire start_request = !requested && tx_pause_enable && fifo_rx_prog_full && !fifo_rx_prog_empty && hold_done;
wire end_request = requested && (!tx_pause_enable || fifo_rx_prog_empty) && hold_done;

// Bit 8 is the global pause, bits 7:0 are the priorities.
// The class changes only while no request is held, at the earliest 16 cycles after the last release.
wire [8:0] selected_mask = pfc ? 9'd1 << pfc_priority : 9'h100;
// In global mode every received class stops the stream, in priority mode the global pause and the own priority.
wire [8:0] honored = class_mask[8] ? 9'h1ff : (9'h100 | class_mask);
wire       received = rx_pause_enable && |(stat_rx_pause_req & honored);

wire stop = !tx_enabled || received;
wire gate_open = in_frame || !stop;
wire paused_now = received && !in_frame;

assign ctl_tx_pause_enable = class_mask;

assign m_tvalid = s_tvalid && gate_open;
assign s_tready = m_tready && gate_open;
assign pause_requested = requested;

always @(posedge clk) begin
    if (rst) begin
        in_frame <= 1'b0;
    end else if (m_tvalid && m_tready) begin
        in_frame <= !s_tlast;
    end
end

always @(posedge clk) begin
    if (rst) begin
        requested <= 1'b0;
        hold <= 5'b0;
        class_mask <= 9'h100;
        ctl_tx_pause_req <= 9'b0;
    end else begin
        if (!hold_done) begin
            hold <= hold + 1'b1;
        end
        if (!requested && hold_done) begin
            class_mask <= selected_mask;
        end
        if (start_request) begin
            requested <= 1'b1;
            hold <= 5'b0;
        end else if (end_request) begin
            requested <= 1'b0;
            hold <= 5'b0;
        end
        ctl_tx_pause_req <= requested ? class_mask : 9'b0;
    end
end

always @(posedge clk) begin
    if (rst || counter_reset) begin
        tx_paused <= 1'b0;
        pause_request_count <= 32'b0;
        tx_paused_count <= 32'b0;
        tx_paused_cycles <= 32'b0;
    end else begin
        tx_paused <= paused_now;
        if (paused_now) begin
            tx_paused_cycles <= tx_paused_cycles + 1'b1;
        end
        if (paused_now && !tx_paused) begin
            tx_paused_count <= tx_paused_count + 1'b1;
        end
        if (start_request) begin
            pause_request_count <= pause_request_count + 1'b1;
        end
    end
end

endmodule
`default_nettype wire
