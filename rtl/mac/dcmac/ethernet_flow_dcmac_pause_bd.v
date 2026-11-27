/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps

// The DCMAC polls six port IDs on its shared pause request interface.
// Each request remains associated with its port until that ID is presented again.
// Honored classes acknowledge after the segmented transmitter has drained.
module ethernet_flow_dcmac_pause_bd (
    input wire clk,
    input wire rst_n,
    input wire [8:0] rx_pause_req,
    input wire [2:0] rx_pause_req_id,
    output wire [8:0] rx_pause_ack,
    output wire [2:0] rx_pause_ack_id,
    input wire [8:0] honored_0,
    input wire [8:0] honored_1,
    input wire [8:0] honored_2,
    input wire [8:0] honored_3,
    input wire [8:0] honored_4,
    input wire [8:0] honored_5,
    input wire paused_0,
    input wire paused_1,
    input wire paused_2,
    input wire paused_3,
    input wire paused_4,
    input wire paused_5,
    input wire flush_0,
    input wire flush_1,
    input wire flush_2,
    input wire flush_3,
    input wire flush_4,
    input wire flush_5,
    output wire stop_0,
    output wire stop_1,
    output wire stop_2,
    output wire stop_3,
    output wire stop_4,
    output wire stop_5,
    output wire [5:0] channel_flush,
    output wire zero,
    output wire [8:0] zero9
);
    wire [5:0] stop;
    assign {stop_5, stop_4, stop_3, stop_2, stop_1, stop_0} = stop;
    assign channel_flush = {flush_5, flush_4, flush_3, flush_2, flush_1, flush_0};
    assign zero = 1'b0;
    assign zero9 = 9'b0;

    ethernet_flow_dcmac_pause core (
        .clk(clk),
        .rst_n(rst_n),
        .rx_pause_req(rx_pause_req),
        .rx_pause_req_id(rx_pause_req_id),
        .rx_pause_ack(rx_pause_ack),
        .rx_pause_ack_id(rx_pause_ack_id),
        .honored({honored_5, honored_4, honored_3, honored_2, honored_1, honored_0}),
        .paused({paused_5, paused_4, paused_3, paused_2, paused_1, paused_0}),
        .stop(stop)
    );
endmodule
`default_nettype wire

