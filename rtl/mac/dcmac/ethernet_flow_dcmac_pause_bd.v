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
    input wire [53:0] honored,
    input wire [5:0] paused,
    output wire [5:0] stop
);
    ethernet_flow_dcmac_pause core (
        .clk(clk),
        .rst_n(rst_n),
        .rx_pause_req(rx_pause_req),
        .rx_pause_req_id(rx_pause_req_id),
        .rx_pause_ack(rx_pause_ack),
        .rx_pause_ack_id(rx_pause_ack_id),
        .honored(honored),
        .paused(paused),
        .stop(stop)
    );
endmodule
`default_nettype wire

