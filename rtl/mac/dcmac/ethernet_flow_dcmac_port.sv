/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps
`include "ethernet_flow_define.v"

// One application port shares its native MAC control and transceivers with the other ports of the DCMAC.
// Register version two exposes common stream counters and reserves native MAC statistics for the shared AXI interface.
module ethernet_flow_dcmac_port #(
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
    input wire [511:0] rx_seg_data,
    input wire [3:0] rx_seg_ena,
    input wire [3:0] rx_seg_eop,
    input wire [3:0] rx_seg_err,
    input wire [15:0] rx_seg_mty,
    input wire rx_seg_valid,
    output wire [511:0] tx_seg_data,
    output wire [3:0] tx_seg_ena,
    output wire [3:0] tx_seg_sop,
    output wire [3:0] tx_seg_eop,
    output wire [3:0] tx_seg_err,
    output wire [15:0] tx_seg_mty,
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
    input wire [3:0] gt_rx_reset_done,
    input wire [3:0] gt_tx_reset_done
);
    localparam integer RX_DEPTH = RX_FIFO_BYTES / 128;
    localparam integer TX_DEPTH = TX_FIFO_BYTES / 128;
    localparam [4:0] RX_LOG2 = $clog2(RX_DEPTH);
    localparam [4:0] TX_LOG2 = $clog2(TX_DEPTH);
    localparam [15:0] RX_HIGH = RX_HIGH_BYTES / 128;
    localparam [15:0] RX_LOW = RX_LOW_BYTES / 128;
    localparam [6:0] GROUP_COUNT = FILTER_GROUPS;
    wire core_reset;
    wire counter_reset;
    wire [7:0] control;
    wire [13:0] max_frame;
    wire [2:0] filter_control;
    wire [47:0] own_address;
    wire [FILTER_GROUPS*48-1:0] group_address;
    wire [FILTER_GROUPS-1:0] group_valid;
    wire [7:0] fifo_status;
    wire [31:0] tx_fifo_count;
    wire [31:0] rx_fifo_count;
    wire [319:0] counters_app;
    wire [607:0] counters_mac;
    wire [607:0] counters_snapshot;
    wire [31:0] status_snapshot;
    wire [31:0] status_mac;
    (* ASYNC_REG = "TRUE" *) reg [7:0] gt_done_meta = 0;
    (* ASYNC_REG = "TRUE" *) reg [7:0] gt_done_sync = 0;
    always @(posedge ap_clk) begin
        if (!ap_rst_n) begin
            gt_done_meta <= 0;
            gt_done_sync <= 0;
        end else begin
            gt_done_meta <= {gt_tx_reset_done, gt_rx_reset_done};
            gt_done_sync <= gt_done_meta;
        end
    end
    wire [31:0] configuration = {4'd0, 4'd2, GROUP_COUNT, `ETHERNET_FLOW_PAUSE_CLASS, 1'b0, TX_LOG2, RX_LOG2, 2'b0};
    ethernet_flow_control_s_axi #(
        .COUNTER_WORDS(32), .FILTER_GROUPS(FILTER_GROUPS),
        .VERSION(2), .HAS_DRP(0), .FEC_DEFAULT(2), .BACKEND_INFO(DCMAC_INDEX * 256 + DCMAC_PORT),
        .HAS_GT_CONTROL(1)
    ) registers (
        .ACLK(ap_clk), .ARESETn(ap_rst_n),
        .AWADDR(s_axi_control_awaddr),
        .AWVALID(s_axi_control_awvalid),
        .AWREADY(s_axi_control_awready),
        .WDATA(s_axi_control_wdata),
        .WSTRB(s_axi_control_wstrb),
        .WVALID(s_axi_control_wvalid),
        .WREADY(s_axi_control_wready),
        .BRESP(s_axi_control_bresp),
        .BVALID(s_axi_control_bvalid),
        .BREADY(s_axi_control_bready),
        .ARADDR(s_axi_control_araddr),
        .ARVALID(s_axi_control_arvalid),
        .ARREADY(s_axi_control_arready),
        .RDATA(s_axi_control_rdata),
        .RRESP(s_axi_control_rresp),
        .RVALID(s_axi_control_rvalid),
        .RREADY(s_axi_control_rready),
        .core_reset(core_reset), .counter_reset(counter_reset),
        .control(control), .pause_timing(), .fec_mode(), .max_frame(max_frame),
        .filter_control(filter_control), .filter_own_address(own_address),
        .filter_group_address(group_address), .filter_group_valid(group_valid),
        .mac_info(32'h04800c82), .layout(32'h00200000),
        .configuration(configuration), .fifo_thresholds({RX_HIGH, RX_LOW}),
        .link_status(status_snapshot), .fifo_status(fifo_status),
        .counters({96'b0, counters_snapshot, counters_app}),
        .gt_rx_reset(gt_rx_reset), .gt_reset_done(gt_done_sync),
        .drp_start(), .drp_write(), .drp_address(), .drp_write_data(),
        .drp_reset(), .drp_busy(1'b0), .drp_read_data(16'b0)
    );

    wire reset_mac;
    wire clear_mac;
    wire ap_run_n = ap_rst_n && !core_reset;
    wire mac_run_n = mac_rst_n && !reset_mac;
    assign channel_flush = !mac_run_n;
    xpm_cdc_single reset_sync (
        .src_clk(ap_clk), .src_in(core_reset), .dest_clk(mac_clk), .dest_out(reset_mac)
    );
    xpm_cdc_single clear_sync (
        .src_clk(ap_clk), .src_in(counter_reset), .dest_clk(mac_clk), .dest_out(clear_mac)
    );
    wire [7:0] control_mac;
    wire [2:0] filter_control_mac;
    wire [47:0] own_address_mac;
    wire [FILTER_GROUPS*48-1:0] group_address_mac;
    wire [FILTER_GROUPS-1:0] group_valid_mac;
    ethernet_flow_sync_bus #(.WIDTH(59)) settings_sync (
        .src_clk(ap_clk), .src_in({control, filter_control, own_address}),
        .dest_clk(mac_clk), .dest_out({control_mac, filter_control_mac, own_address_mac})
    );
    // Each group address and its valid bit cross together in one snapshot.
    generate
        for (genvar g = 0; g < FILTER_GROUPS; g = g + 1) begin : group_sync
            ethernet_flow_sync_bus #(.WIDTH(49)) crossing (
                .src_clk(ap_clk), .src_in({group_valid[g], group_address[g*48 +: 48]}),
                .dest_clk(mac_clk), .dest_out({group_valid_mac[g], group_address_mac[g*48 +: 48]})
            );
        end
    endgenerate

    wire [1023:0] slice_data, pad_data, guard_data, fifo_rx_data, mac_tx_data, mac_rx_data;
    wire [127:0] slice_keep, pad_keep, guard_keep, fifo_rx_keep, mac_tx_keep, mac_rx_keep;
    wire slice_last, slice_user, slice_valid, slice_ready;
    wire pad_last, pad_valid, pad_ready;
    wire guard_last, guard_user, guard_valid, guard_ready;
    wire fifo_rx_last, fifo_rx_user, fifo_rx_valid, fifo_rx_ready;
    wire mac_tx_last, mac_tx_user, mac_tx_valid, mac_tx_ready;
    wire mac_rx_last, mac_rx_user, mac_rx_valid;
    wire tx_oversize, tx_foreign_source, rx_dropped, rx_cut, rx_filtered, rx_written;
    ethernet_flow_register_slice #(.WIDTH(1154)) tx_slice (
        .clk(ap_clk), .rst_n(ap_run_n),
        .s_data({tx_axis_tuser, tx_axis_tlast, tx_axis_tkeep, tx_axis_tdata}),
        .s_valid(tx_axis_tvalid), .s_ready(tx_axis_tready),
        .m_data({slice_user, slice_last, slice_keep, slice_data}),
        .m_valid(slice_valid), .m_ready(slice_ready)
    );
    ethernet_flow_padding #(.DATA_WIDTH(1024)) padding (
        .clk(ap_clk), .rst_n(ap_run_n), .s_axis_tdata(slice_data),
        .s_axis_tkeep(slice_keep), .s_axis_tlast(slice_last), .s_axis_tvalid(slice_valid),
        .s_axis_tready(slice_ready), .m_axis_tdata(pad_data), .m_axis_tkeep(pad_keep),
        .m_axis_tlast(pad_last), .m_axis_tvalid(pad_valid), .m_axis_tready(pad_ready)
    );
    ethernet_flow_tx_guard #(.DATA_WIDTH(1024)) guard (
        .clk(ap_clk), .rst_n(ap_run_n), .max_frame(max_frame), .own_address(own_address),
        .s_axis_tdata(pad_data), .s_axis_tkeep(pad_keep), .s_axis_tlast(pad_last),
        .s_axis_tuser(slice_user), .s_axis_tvalid(pad_valid), .s_axis_tready(pad_ready),
        .m_axis_tdata(guard_data), .m_axis_tkeep(guard_keep), .m_axis_tlast(guard_last),
        .m_axis_tuser(guard_user), .m_axis_tvalid(guard_valid), .m_axis_tready(guard_ready),
        .oversize(tx_oversize), .foreign_source(tx_foreign_source)
    );
    ethernet_flow_io #(
        .DATA_WIDTH(1024), .RX_DEPTH(RX_DEPTH), .TX_DEPTH(TX_DEPTH),
        .RX_PROG_FULL(RX_HIGH), .RX_PROG_EMPTY(RX_LOW), .FILTER_GROUPS(FILTER_GROUPS)
    ) fifo (
        .ap_clk(ap_clk), .ap_rst_n(ap_run_n),
        .tx_axis_tdata(guard_data), .tx_axis_tkeep(guard_keep), .tx_axis_tlast(guard_last),
        .tx_axis_tuser(guard_user), .tx_axis_tvalid(guard_valid), .tx_axis_tready(guard_ready),
        .rx_axis_tdata(fifo_rx_data), .rx_axis_tkeep(fifo_rx_keep), .rx_axis_tlast(fifo_rx_last),
        .rx_axis_tuser(fifo_rx_user), .rx_axis_tvalid(fifo_rx_valid), .rx_axis_tready(fifo_rx_ready),
        .tx_clk(mac_clk), .mac_tx_tdata(mac_tx_data), .mac_tx_tkeep(mac_tx_keep),
        .mac_tx_tlast(mac_tx_last), .mac_tx_tuser(mac_tx_user),
        .mac_tx_tvalid(mac_tx_valid), .mac_tx_tready(mac_tx_ready),
        .rx_clk(mac_clk), .rx_rst_n(mac_run_n),
        .mac_rx_tdata(mac_rx_data), .mac_rx_tkeep(mac_rx_keep), .mac_rx_tlast(mac_rx_last),
        .mac_rx_tuser(mac_rx_user), .mac_rx_tvalid(mac_rx_valid),
        .filter_enable(filter_control_mac[0]), .filter_broadcast(filter_control_mac[1]),
        .filter_all_groups(filter_control_mac[2]), .filter_own_address(own_address_mac),
        .filter_group_address(group_address_mac), .filter_group_valid(group_valid_mac),
        .fifo_tx_prog_full(fifo_status[0]), .fifo_tx_almost_full(fifo_status[1]),
        .fifo_tx_prog_empty_t(), .fifo_tx_almost_empty_t(),
        .fifo_rx_prog_full_r(rx_full), .fifo_rx_almost_full_r(rx_almost_full),
        .fifo_rx_prog_empty(fifo_status[6]), .fifo_rx_almost_empty(fifo_status[7]),
        .tx_fifo_count(tx_fifo_count), .rx_fifo_count(rx_fifo_count),
        .rx_written(rx_written), .rx_dropped(rx_dropped), .rx_cut(rx_cut), .rx_filtered(rx_filtered)
    );
    assign fifo_status[3:2] = 0;
    wire rx_full, rx_almost_full;
    xpm_cdc_array_single #(.WIDTH(2)) fifo_flags (
        .src_clk(mac_clk), .src_in({rx_almost_full, rx_full}),
        .dest_clk(ap_clk), .dest_out(fifo_status[5:4])
    );
    ethernet_flow_register_slice #(.WIDTH(1154)) rx_slice (
        .clk(ap_clk), .rst_n(ap_run_n),
        .s_data({fifo_rx_user, fifo_rx_last, fifo_rx_keep, fifo_rx_data}),
        .s_valid(fifo_rx_valid), .s_ready(fifo_rx_ready),
        .m_data({rx_axis_tuser, rx_axis_tlast, rx_axis_tkeep, rx_axis_tdata}),
        .m_valid(rx_axis_tvalid), .m_ready(rx_axis_tready)
    );
    ethernet_flow_dcmac_rx receiver (
        .clk(mac_clk), .rst_n(mac_run_n), .seg_data(rx_seg_data), .seg_ena(rx_seg_ena),
        .seg_eop(rx_seg_eop), .seg_err(rx_seg_err), .seg_mty(rx_seg_mty), .seg_valid(rx_seg_valid),
        .m_axis_tdata(mac_rx_data), .m_axis_tkeep(mac_rx_keep), .m_axis_tlast(mac_rx_last),
        .m_axis_tuser(mac_rx_user), .m_axis_tvalid(mac_rx_valid)
    );
    ethernet_flow_dcmac_tx transmitter (
        .clk(mac_clk), .rst_n(mac_run_n),
        .s_axis_tdata(mac_tx_data), .s_axis_tkeep(mac_tx_keep), .s_axis_tlast(mac_tx_last),
        .s_axis_tuser(mac_tx_user), .s_axis_tvalid(mac_tx_valid), .s_axis_tready(mac_tx_ready),
        .pause_requested(pause_stop || !control_mac[0]), .paused(paused),
        .seg_data(tx_seg_data), .seg_ena(tx_seg_ena), .seg_sop(tx_seg_sop),
        .seg_eop(tx_seg_eop), .seg_err(tx_seg_err), .seg_mty(tx_seg_mty),
        .seg_valid(tx_seg_valid), .seg_ready(tx_seg_ready)
    );
    wire [8:0] pause_class;
    assign tx_pause_enable = pause_class;
    wire pause_requested;
    wire [31:0] pause_requests;
    assign pause_honored = !control_mac[2] ? 9'b0 : pause_class[8] ? 9'h1ff : 9'h100 | pause_class;
    // The common pause generator controls requests to the peer and the segmented packer owns the transmit gate.
    ethernet_flow_pause request_generator (
        .clk(mac_clk), .rst(!mac_run_n), .tx_pause_enable(control_mac[3]),
        .rx_pause_enable(1'b0), .pfc(control_mac[7]), .pfc_priority(control_mac[6:4]),
        .fifo_rx_prog_full(rx_full), .fifo_rx_prog_empty(rx_fifo_count <= RX_LOW),
        .stat_rx_pause_req(9'b0), .tx_enabled(1'b1),
        .s_tvalid(1'b0), .s_tready(), .s_tlast(1'b0), .m_tvalid(), .m_tready(1'b0),
        .ctl_tx_pause_req(tx_pause_req), .ctl_tx_pause_enable(pause_class),
        .pause_requested(pause_requested), .tx_paused(), .counter_reset(clear_mac),
        .pause_request_count(pause_requests), .tx_paused_count(), .tx_paused_cycles()
    );
    assign status_mac = {13'b0, paused, pause_stop, pause_requested, (paused && pause_stop), control_mac[0], 14'b0};
    ethernet_flow_sync_bus #(.WIDTH(32)) status_sync (
        .src_clk(mac_clk), .src_in(status_mac), .dest_clk(ap_clk), .dest_out(status_snapshot)
    );
    ethernet_flow_dcmac_monitor monitor (
        .ap_clk(ap_clk), .ap_rst_n(ap_run_n), .clear(counter_reset),
        .tx_valid(tx_axis_tvalid), .tx_ready(tx_axis_tready), .tx_last(tx_axis_tlast),
        .rx_valid(rx_axis_tvalid), .rx_ready(rx_axis_tready), .rx_last(rx_axis_tlast),
        .rx_user(rx_axis_tuser), .tx_oversize(tx_oversize), .tx_foreign_source(tx_foreign_source),
        .tx_fifo_count(tx_fifo_count), .counters_app(counters_app),
        .mac_clk(mac_clk), .mac_rst_n(mac_run_n), .clear_mac(clear_mac),
        .tx_seg_valid(tx_seg_valid && tx_seg_ready), .tx_seg_ena(tx_seg_ena),
        .tx_seg_eop(tx_seg_eop), .tx_seg_mty(tx_seg_mty),
        .rx_seg_valid(rx_seg_valid), .rx_seg_ena(rx_seg_ena),
        .rx_seg_eop(rx_seg_eop), .rx_seg_mty(rx_seg_mty),
        .rx_dropped(rx_dropped), .rx_filtered(rx_filtered), .rx_cut(rx_cut),
        .rx_written(rx_written), .rx_fifo_count(rx_fifo_count),
        .pause_requested(pause_requested), .pause_requests(pause_requests),
        .tx_paused(paused && pause_stop), .counters_mac(counters_mac)
    );
    ethernet_flow_sync_bus #(.WIDTH(608)) counters_sync (
        .src_clk(mac_clk), .src_in(counters_mac), .dest_clk(ap_clk), .dest_out(counters_snapshot)
    );
endmodule

`default_nettype wire

