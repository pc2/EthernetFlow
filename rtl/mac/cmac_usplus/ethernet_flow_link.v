/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps

// Brings the link up, the receiver is enabled after its reset, the transmitter sends remote fault
// until the receiver is aligned and transmits frames from then on.
module ethernet_flow_link(
    input wire  rx_clk,
    input wire  rx_rst,
    input wire  stat_rx_aligned,
    output reg  ctl_rx_enable,
    output wire ctl_rx_force_resync,
    output wire ctl_rx_test_pattern,

    input wire  tx_clk,
    input wire  tx_rst,
    output reg  ctl_tx_enable,
    output reg  ctl_tx_send_rfi,
    output wire ctl_tx_send_lfi,
    output wire ctl_tx_send_idle,
    output wire ctl_tx_test_pattern,
    output wire rx_aligned_t
);

assign ctl_rx_force_resync = 1'b0;
assign ctl_rx_test_pattern = 1'b0;
assign ctl_tx_send_lfi = 1'b0;
assign ctl_tx_send_idle = 1'b0;
assign ctl_tx_test_pattern = 1'b0;

always @(posedge rx_clk) begin
    if (rx_rst) begin
        ctl_rx_enable <= 1'b0;
    end else begin
        ctl_rx_enable <= 1'b1;
    end
end

xpm_cdc_single #(
    .DEST_SYNC_FF   (4),
    .INIT_SYNC_FF   (1),
    .SIM_ASSERT_CHK (0),
    .SRC_INPUT_REG  (1)
) aligned_sync (
    .src_clk    (rx_clk),
    .src_in     (stat_rx_aligned),
    .dest_clk   (tx_clk),
    .dest_out   (rx_aligned_t)
);

always @(posedge tx_clk) begin
    if (tx_rst) begin
        ctl_tx_enable <= 1'b0;
        ctl_tx_send_rfi <= 1'b0;
    end else if (!rx_aligned_t) begin
        ctl_tx_enable <= 1'b0;
        ctl_tx_send_rfi <= 1'b1;
    end else begin
        ctl_tx_enable <= 1'b1;
        ctl_tx_send_rfi <= 1'b0;
    end
end

endmodule
`default_nettype wire
