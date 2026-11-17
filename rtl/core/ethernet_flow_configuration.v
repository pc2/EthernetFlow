/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps
`include "ethernet_flow_define.v"

// The build parameters as the host reads them.
//   configuration bits 1:0 padding mode, 6:2 RX FIFO depth log2, 11:7 TX FIFO depth log2, 12 hardware emulation,
//   16:13 pause class at reset, 23:17 receive filter group entries, 27:24 FEC mode at reset
//   fifo thresholds bits 31:16 RX FIFO pause request threshold, 15:0 release threshold
module ethernet_flow_configuration(
    output wire [31:0] configuration,
    output wire [31:0] fifo_thresholds
);

localparam
    PADDING_MODE = 2'd`ETHERNET_FLOW_PADDING_MODE,
    RX_FIFO_DEPTH_LOG2 = 5'd`ETHERNET_FLOW_RX_FIFO_DEPTH_LOG2,
    TX_FIFO_DEPTH_LOG2 = 5'd`ETHERNET_FLOW_TX_FIFO_DEPTH_LOG2,
    FEC = `ETHERNET_FLOW_FEC,
    PAUSE_CLASS = `ETHERNET_FLOW_PAUSE_CLASS,
    FILTER_GROUPS = 7'd`ETHERNET_FLOW_RX_FILTER_GROUPS,
`ifdef ETHERNET_FLOW_HW_EMU
    HW_EMU = 1'b1,
`else
    HW_EMU = 1'b0,
`endif
    RX_FIFO_PROG_FULL = 16'd`ETHERNET_FLOW_RX_FIFO_PROG_FULL,
    RX_FIFO_PROG_EMPTY = 16'd`ETHERNET_FLOW_RX_FIFO_PROG_EMPTY;

assign configuration = {
    4'b0,
    FEC,
    FILTER_GROUPS,
    PAUSE_CLASS,
    HW_EMU,
    TX_FIFO_DEPTH_LOG2,
    RX_FIFO_DEPTH_LOG2,
    PADDING_MODE
};

assign fifo_thresholds = {
    RX_FIFO_PROG_FULL,
    RX_FIFO_PROG_EMPTY
};

endmodule
`default_nettype wire
