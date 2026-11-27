/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps
`include "ethernet_flow_define.v"

// One application port shares its native MAC control and transceivers with the other ports of the DCMAC.
// Register version two exposes common stream counters and reserves native MAC statistics for the shared AXI interface.
module ethernet_flow_dcmac_port_bd #(
    parameter integer RX_FIFO_BYTES = 131072,
    parameter integer TX_FIFO_BYTES = 32768,
    parameter integer RX_HIGH_BYTES = 65536,
    parameter integer RX_LOW_BYTES = 16384,
    parameter integer FILTER_GROUPS = 32,
    parameter integer DCMAC_INDEX = 0,
    parameter integer DCMAC_PORT = 0
)(
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axi_control:tx_axis:rx_axis, ASSOCIATED_RESET ap_rst_n" *)
    input wire ap_clk,
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input wire ap_rst_n,
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_RESET mac_rst_n" *)
    input wire mac_clk,
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input wire mac_rst_n,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control AWADDR" *)
    input wire [11:0] s_axi_control_awaddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control AWVALID" *)
    input wire s_axi_control_awvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control AWREADY" *)
    output wire s_axi_control_awready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control WDATA" *)
    input wire [31:0] s_axi_control_wdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control WSTRB" *)
    input wire [3:0] s_axi_control_wstrb,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control WVALID" *)
    input wire s_axi_control_wvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control WREADY" *)
    output wire s_axi_control_wready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control BRESP" *)
    output wire [1:0] s_axi_control_bresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control BVALID" *)
    output wire s_axi_control_bvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control BREADY" *)
    input wire s_axi_control_bready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control ARADDR" *)
    input wire [11:0] s_axi_control_araddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control ARVALID" *)
    input wire s_axi_control_arvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control ARREADY" *)
    output wire s_axi_control_arready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control RDATA" *)
    output wire [31:0] s_axi_control_rdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control RRESP" *)
    output wire [1:0] s_axi_control_rresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control RVALID" *)
    output wire s_axi_control_rvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 s_axi_control RREADY" *)
    input wire s_axi_control_rready,
    input wire [1023:0] tx_axis_tdata,
    input wire [127:0] tx_axis_tkeep,
    input wire tx_axis_tlast,
    input wire tx_axis_tuser,
    input wire tx_axis_tvalid,
    output wire tx_axis_tready,
    output wire [1023:0] rx_axis_tdata,
    output wire [127:0] rx_axis_tkeep,
    output wire rx_axis_tlast,
    output wire rx_axis_tuser,
    output wire rx_axis_tvalid,
    input wire rx_axis_tready,
    input wire [127:0] rx_seg_data_0,
    input wire [127:0] rx_seg_data_1,
    input wire [127:0] rx_seg_data_2,
    input wire [127:0] rx_seg_data_3,
    input wire rx_seg_ena_0,
    input wire rx_seg_ena_1,
    input wire rx_seg_ena_2,
    input wire rx_seg_ena_3,
    input wire rx_seg_eop_0,
    input wire rx_seg_eop_1,
    input wire rx_seg_eop_2,
    input wire rx_seg_eop_3,
    input wire rx_seg_err_0,
    input wire rx_seg_err_1,
    input wire rx_seg_err_2,
    input wire rx_seg_err_3,
    input wire [3:0] rx_seg_mty_0,
    input wire [3:0] rx_seg_mty_1,
    input wire [3:0] rx_seg_mty_2,
    input wire [3:0] rx_seg_mty_3,
    input wire rx_seg_valid,
    output wire [127:0] tx_seg_data_0,
    output wire [127:0] tx_seg_data_1,
    output wire [127:0] tx_seg_data_2,
    output wire [127:0] tx_seg_data_3,
    output wire tx_seg_ena_0,
    output wire tx_seg_ena_1,
    output wire tx_seg_ena_2,
    output wire tx_seg_ena_3,
    output wire tx_seg_sop_0,
    output wire tx_seg_sop_1,
    output wire tx_seg_sop_2,
    output wire tx_seg_sop_3,
    output wire tx_seg_eop_0,
    output wire tx_seg_eop_1,
    output wire tx_seg_eop_2,
    output wire tx_seg_eop_3,
    output wire tx_seg_err_0,
    output wire tx_seg_err_1,
    output wire tx_seg_err_2,
    output wire tx_seg_err_3,
    output wire [3:0] tx_seg_mty_0,
    output wire [3:0] tx_seg_mty_1,
    output wire [3:0] tx_seg_mty_2,
    output wire [3:0] tx_seg_mty_3,
    output wire tx_seg_valid,
    input wire tx_seg_ready,
    input wire pause_stop,
    output wire paused,
    output wire [8:0] pause_honored,
    output wire [8:0] tx_pause_req,
    output wire [8:0] tx_pause_enable,
    output wire channel_flush,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 gt_rx_reset RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_HIGH" *)
    output wire gt_rx_reset,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 gt_startup_reset RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_HIGH" *)
    input wire gt_startup_reset,
    input wire gt_rx_reset_done_0,
    input wire gt_rx_reset_done_1,
    input wire gt_rx_reset_done_2,
    input wire gt_rx_reset_done_3,
    input wire gt_tx_reset_done_0,
    input wire gt_tx_reset_done_1,
    input wire gt_tx_reset_done_2,
    input wire gt_tx_reset_done_3
);
    wire [511:0] rx_seg_data;
    wire [3:0] rx_seg_ena;
    wire [3:0] rx_seg_eop;
    wire [3:0] rx_seg_err;
    wire [15:0] rx_seg_mty;
    wire [511:0] tx_seg_data;
    wire [3:0] tx_seg_ena;
    wire [3:0] tx_seg_sop;
    wire [3:0] tx_seg_eop;
    wire [3:0] tx_seg_err;
    wire [15:0] tx_seg_mty;
    wire gt_rx_request;

    // Segment zero carries the least significant data and sideband bits.
    assign rx_seg_data = {rx_seg_data_3, rx_seg_data_2, rx_seg_data_1, rx_seg_data_0};
    assign rx_seg_ena = {rx_seg_ena_3, rx_seg_ena_2, rx_seg_ena_1, rx_seg_ena_0};
    assign rx_seg_eop = {rx_seg_eop_3, rx_seg_eop_2, rx_seg_eop_1, rx_seg_eop_0};
    assign rx_seg_err = {rx_seg_err_3, rx_seg_err_2, rx_seg_err_1, rx_seg_err_0};
    assign rx_seg_mty = {rx_seg_mty_3, rx_seg_mty_2, rx_seg_mty_1, rx_seg_mty_0};
    assign {tx_seg_data_3, tx_seg_data_2, tx_seg_data_1, tx_seg_data_0} = tx_seg_data;
    assign {tx_seg_ena_3, tx_seg_ena_2, tx_seg_ena_1, tx_seg_ena_0} = tx_seg_ena;
    assign {tx_seg_sop_3, tx_seg_sop_2, tx_seg_sop_1, tx_seg_sop_0} = tx_seg_sop;
    assign {tx_seg_eop_3, tx_seg_eop_2, tx_seg_eop_1, tx_seg_eop_0} = tx_seg_eop;
    assign {tx_seg_err_3, tx_seg_err_2, tx_seg_err_1, tx_seg_err_0} = tx_seg_err;
    assign {tx_seg_mty_3, tx_seg_mty_2, tx_seg_mty_1, tx_seg_mty_0} = tx_seg_mty;
    assign gt_rx_reset = gt_startup_reset | gt_rx_request;

    ethernet_flow_dcmac_port #(
        .RX_FIFO_BYTES(RX_FIFO_BYTES),
        .TX_FIFO_BYTES(TX_FIFO_BYTES),
        .RX_HIGH_BYTES(RX_HIGH_BYTES),
        .RX_LOW_BYTES(RX_LOW_BYTES),
        .FILTER_GROUPS(FILTER_GROUPS),
        .DCMAC_INDEX(DCMAC_INDEX),
        .DCMAC_PORT(DCMAC_PORT)
    ) core (
        .gt_rx_reset(gt_rx_request),
        .gt_rx_reset_done({gt_rx_reset_done_3, gt_rx_reset_done_2, gt_rx_reset_done_1, gt_rx_reset_done_0}),
        .gt_tx_reset_done({gt_tx_reset_done_3, gt_tx_reset_done_2, gt_tx_reset_done_1, gt_tx_reset_done_0}),
        .ap_clk(ap_clk),
        .ap_rst_n(ap_rst_n),
        .mac_clk(mac_clk),
        .mac_rst_n(mac_rst_n),
        .s_axi_control_awaddr(s_axi_control_awaddr),
        .s_axi_control_awvalid(s_axi_control_awvalid),
        .s_axi_control_awready(s_axi_control_awready),
        .s_axi_control_wdata(s_axi_control_wdata),
        .s_axi_control_wstrb(s_axi_control_wstrb),
        .s_axi_control_wvalid(s_axi_control_wvalid),
        .s_axi_control_wready(s_axi_control_wready),
        .s_axi_control_bresp(s_axi_control_bresp),
        .s_axi_control_bvalid(s_axi_control_bvalid),
        .s_axi_control_bready(s_axi_control_bready),
        .s_axi_control_araddr(s_axi_control_araddr),
        .s_axi_control_arvalid(s_axi_control_arvalid),
        .s_axi_control_arready(s_axi_control_arready),
        .s_axi_control_rdata(s_axi_control_rdata),
        .s_axi_control_rresp(s_axi_control_rresp),
        .s_axi_control_rvalid(s_axi_control_rvalid),
        .s_axi_control_rready(s_axi_control_rready),
        .tx_axis_tdata(tx_axis_tdata),
        .tx_axis_tkeep(tx_axis_tkeep),
        .tx_axis_tlast(tx_axis_tlast),
        .tx_axis_tuser(tx_axis_tuser),
        .tx_axis_tvalid(tx_axis_tvalid),
        .tx_axis_tready(tx_axis_tready),
        .rx_axis_tdata(rx_axis_tdata),
        .rx_axis_tkeep(rx_axis_tkeep),
        .rx_axis_tlast(rx_axis_tlast),
        .rx_axis_tuser(rx_axis_tuser),
        .rx_axis_tvalid(rx_axis_tvalid),
        .rx_axis_tready(rx_axis_tready),
        .rx_seg_data(rx_seg_data),
        .rx_seg_ena(rx_seg_ena),
        .rx_seg_eop(rx_seg_eop),
        .rx_seg_err(rx_seg_err),
        .rx_seg_mty(rx_seg_mty),
        .rx_seg_valid(rx_seg_valid),
        .tx_seg_data(tx_seg_data),
        .tx_seg_ena(tx_seg_ena),
        .tx_seg_sop(tx_seg_sop),
        .tx_seg_eop(tx_seg_eop),
        .tx_seg_err(tx_seg_err),
        .tx_seg_mty(tx_seg_mty),
        .tx_seg_valid(tx_seg_valid),
        .tx_seg_ready(tx_seg_ready),
        .pause_stop(pause_stop),
        .paused(paused),
        .pause_honored(pause_honored),
        .tx_pause_req(tx_pause_req),
        .tx_pause_enable(tx_pause_enable),
        .channel_flush(channel_flush)
    );
endmodule
`default_nettype wire

