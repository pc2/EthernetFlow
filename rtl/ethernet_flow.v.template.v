//
// Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
// SPDX-License-Identifier: MIT
//
`default_nettype none
`include "ethernet_flow_define.v"

module ethernet_flow_@@@instance@@@ (
// Platform axi/axis ports
    input wire           ap_clk,
    input wire           ap_rst_n,

// TX/RX AXIS interface
    output wire [511:0]  rx_axis_tdata,
    output wire          rx_axis_tvalid,
    input wire           rx_axis_tready,
    output wire          rx_axis_tlast,
    output wire [63:0]   rx_axis_tkeep,

    input wire  [511:0]  tx_axis_tdata,
    input wire           tx_axis_tvalid,
    output wire          tx_axis_tready,
    input wire           tx_axis_tlast,
    input wire  [63:0]   tx_axis_tkeep,

  // AXI4-Lite slave interface
    input wire           s_axi_control_awvalid,
    output wire          s_axi_control_awready,
    input wire  [11:0]   s_axi_control_awaddr ,
    input wire           s_axi_control_wvalid ,
    output wire          s_axi_control_wready ,
    input wire  [31:0]   s_axi_control_wdata  ,
    input wire  [3:0]    s_axi_control_wstrb  ,
    input wire           s_axi_control_arvalid,
    output wire          s_axi_control_arready,
    input wire  [11:0]   s_axi_control_araddr ,
    output wire          s_axi_control_rvalid ,
    input wire           s_axi_control_rready ,
    output wire [31:0]   s_axi_control_rdata  ,
    output wire [1:0]    s_axi_control_rresp  ,
    output wire          s_axi_control_bvalid ,
    input wire           s_axi_control_bready ,
`ifndef ETHERNET_FLOW_HW_EMU
    output wire [1:0]    s_axi_control_bresp  ,

// GT ref clock
    input wire           gt_refclk_@@@instance@@@_p,
    input wire           gt_refclk_@@@instance@@@_n,
    input wire  [3:0]    gt_rxp_in,
    input wire  [3:0]    gt_rxn_in,
    output wire [3:0]    gt_txp_out,
    output wire [3:0]    gt_txn_out,

// free running clock of the platform
    input wire           init_clk
`else
    output wire [1:0]    s_axi_control_bresp
`endif
);

// control register signals
wire            core_reset;
wire            counter_reset;
wire [7:0]      control;
wire [31:0]     pause_timing;
wire [31:0]     configuration;
wire [31:0]     fifo_thresholds;
wire [31:0]     link_status;
wire [7:0]      fifo_status;

// The software reset holds the MAC, the FIFOs and the link logic in reset.
// The combined reset is registered, so the reset synchronizers see a flop and no logic.
reg             ap_rst_n_core = 1'b0;
always @(posedge ap_clk) begin
    ap_rst_n_core <= ap_rst_n && !core_reset;
end

// MAC clock domains
wire            tx_clk;
wire            rx_clk;
wire            usr_tx_reset;
wire            usr_rx_reset;
wire            sys_reset;
wire            init_clk_i;
wire            ap_rst_n_t;
wire            ap_rst_n_r;
wire            tx_rst;
wire            rx_rst;
assign tx_rst = usr_tx_reset || !ap_rst_n_t;
assign rx_rst = usr_rx_reset || !ap_rst_n_r;

`ifndef ETHERNET_FLOW_HW_EMU
wire            ap_rst_n_i;
assign init_clk_i = init_clk;

xpm_cdc_async_rst reset_sync_0 (
    .src_arst   (ap_rst_n_core),
    .dest_clk   (init_clk),
    .dest_arst  (ap_rst_n_i)
);

ethernet_flow_reset ethernet_flow_reset_0 (
    .init_clk   (init_clk),
    .ap_rst_n_i (ap_rst_n_i),
    .sys_reset  (sys_reset)
);
`else
assign init_clk_i = ap_clk;
assign sys_reset = !ap_rst_n_core;
`endif

xpm_cdc_async_rst reset_sync_1 (
    .src_arst   (ap_rst_n_core),
    .dest_clk   (tx_clk),
    .dest_arst  (ap_rst_n_t)
);

xpm_cdc_async_rst reset_sync_2 (
    .src_arst   (ap_rst_n_core),
    .dest_clk   (rx_clk),
    .dest_arst  (ap_rst_n_r)
);

// control bits in the MAC clock domains
// The bits cross one by one without a handshake, the host writes them rarely, RS-FEC changes under a core reset
// and the pause class only between pause requests.
wire [7:0]      control_t;
wire [7:0]      control_r;
wire [31:0]     pause_timing_t;
wire            counter_reset_t;
wire            counter_reset_r;

xpm_cdc_array_single #(.WIDTH(8)) control_sync_0 (
    .src_in     (control),
    .src_clk    (ap_clk),
    .dest_clk   (tx_clk),
    .dest_out   (control_t)
);

xpm_cdc_array_single #(.WIDTH(8)) control_sync_1 (
    .src_in     (control),
    .src_clk    (ap_clk),
    .dest_clk   (rx_clk),
    .dest_out   (control_r)
);

xpm_cdc_array_single #(.WIDTH(32)) pause_timing_sync (
    .src_in     (pause_timing),
    .src_clk    (ap_clk),
    .dest_clk   (tx_clk),
    .dest_out   (pause_timing_t)
);

xpm_cdc_single counter_reset_sync_0 (
    .src_in     (counter_reset),
    .src_clk    (ap_clk),
    .dest_clk   (tx_clk),
    .dest_out   (counter_reset_t)
);

xpm_cdc_single counter_reset_sync_1 (
    .src_in     (counter_reset),
    .src_clk    (ap_clk),
    .dest_clk   (rx_clk),
    .dest_out   (counter_reset_r)
);

wire            rs_fec_t = control_t[0];
wire            rs_fec_r = control_r[0];
wire            rx_pause_enable_t = control_t[2];
wire            tx_pause_enable_t = control_t[3];
wire [2:0]      pfc_priority_t = control_t[6:4];
wire            pfc_t = control_t[7];
wire [11:0]     gt_loopback_in = control[1] ? {4{3'b010}} : 12'b0;

// MAC stream signals
wire [511:0]    mac_tx_tdata;
wire [63:0]     mac_tx_tkeep;
wire            mac_tx_tlast;
wire            fifo_tx_tvalid;
wire            fifo_tx_tready;
wire            mac_tx_tvalid;
wire            mac_tx_tready;

wire [511:0]    mac_rx_tdata;
wire [63:0]     mac_rx_tkeep;
wire            mac_rx_tlast;
wire            mac_rx_tvalid;

// MAC control and status signals
wire            ctl_rx_enable;
wire            ctl_rx_force_resync;
wire            ctl_rx_test_pattern;
wire            ctl_tx_enable;
wire            ctl_tx_send_rfi;
wire            ctl_tx_send_lfi;
wire            ctl_tx_send_idle;
wire            ctl_tx_test_pattern;
wire [8:0]      ctl_tx_pause_req;
wire [8:0]      ctl_tx_pause_enable;
wire            rx_aligned_t;

wire            stat_rx_aligned;
wire            stat_rx_aligned_err;
wire            stat_rx_misaligned;
wire            stat_rx_status;
wire            stat_rx_hi_ber;
wire            stat_rx_remote_fault;
wire            stat_rx_local_fault;
wire            stat_rx_got_signal_os;
wire [19:0]     stat_rx_block_lock;
wire [8:0]      stat_rx_pause_req;
wire            stat_tx_local_fault;
wire [3:0]      gt_powergood;

wire [2:0]      stat_rx_total_packets;
wire            stat_rx_total_good_packets;
wire [6:0]      stat_rx_total_bytes;
wire [13:0]     stat_rx_total_good_bytes;
wire [2:0]      stat_rx_bad_fcs;
wire [2:0]      stat_rx_stomped_fcs;
wire [2:0]      stat_rx_undersize;
wire [2:0]      stat_rx_fragment;
wire            stat_rx_oversize;
wire            stat_rx_toolong;
wire            stat_rx_jabber;
wire [2:0]      stat_rx_packet_small;
wire            stat_rx_packet_large;
wire            stat_rx_pause;
wire            stat_rx_user_pause;
wire [2:0]      stat_rx_bad_code;
wire            stat_tx_total_packets;
wire            stat_tx_total_good_packets;
wire [5:0]      stat_tx_total_bytes;
wire [13:0]     stat_tx_total_good_bytes;
wire            stat_tx_bad_fcs;
wire            stat_tx_pause;
wire            stat_tx_user_pause;
wire            stat_tx_frame_error;

// data path
wire [511:0]    pad_tdata;
wire [63:0]     pad_tkeep;
wire            pad_tlast;
wire            pad_tvalid;
wire            pad_tready;

wire            fifo_tx_prog_full;
wire            fifo_tx_almost_full;
wire            fifo_tx_prog_empty_t;
wire            fifo_tx_almost_empty_t;
wire            fifo_rx_prog_full_r;
wire            fifo_rx_almost_full_r;
wire            fifo_rx_prog_empty;
wire            fifo_rx_almost_empty;
wire            rx_written;
wire            rx_dropped;
wire            rx_filtered;

// Receive filter settings, written in the kernel clock domain and used in the MAC receive clock domain.
// Every bus crosses as one consistent snapshot, the group table in parts that the handshake width allows,
// so a change applies from a frame boundary on and never mixes two addresses.
localparam integer FILTER_GROUPS = `ETHERNET_FLOW_RX_FILTER_GROUPS;
localparam integer FILTER_PART = 16;
localparam integer FILTER_PARTS = (FILTER_GROUPS + FILTER_PART - 1) / FILTER_PART;

wire [2:0]                  filter_control;
wire [47:0]                 filter_own_address;
wire [FILTER_GROUPS*48-1:0] filter_group_address;
wire [FILTER_GROUPS-1:0]    filter_group_valid;
wire [2:0]                  filter_control_r;
wire [47:0]                 filter_own_address_r;
wire [FILTER_GROUPS*48-1:0] filter_group_address_r;
wire [FILTER_GROUPS-1:0]    filter_group_valid_r;

ethernet_flow_sync_bus #(.WIDTH(51)) filter_sync (
    .src_clk    (ap_clk),
    .src_in     ({filter_control, filter_own_address}),
    .dest_clk   (rx_clk),
    .dest_out   ({filter_control_r, filter_own_address_r})
);

genvar filter_part;
generate
    for (filter_part = 0; filter_part < FILTER_PARTS; filter_part = filter_part + 1) begin : filter_group_sync
        localparam integer FIRST = filter_part * FILTER_PART;
        localparam integer COUNT = FILTER_GROUPS - FIRST < FILTER_PART ? FILTER_GROUPS - FIRST : FILTER_PART;
        ethernet_flow_sync_bus #(.WIDTH(COUNT*49)) group_sync (
            .src_clk    (ap_clk),
            .src_in     ({filter_group_valid[FIRST +: COUNT], filter_group_address[FIRST*48 +: COUNT*48]}),
            .dest_clk   (rx_clk),
            .dest_out   ({filter_group_valid_r[FIRST +: COUNT], filter_group_address_r[FIRST*48 +: COUNT*48]})
        );
    end
endgenerate

ethernet_flow_padding #(
    .PADDING_MODE   (`ETHERNET_FLOW_PADDING_MODE)
) ethernet_flow_padding_0 (
    .clk            (ap_clk),
    .rst_n          (ap_rst_n_core),
    .s_axis_tdata   (tx_axis_tdata),
    .s_axis_tkeep   (tx_axis_tkeep),
    .s_axis_tlast   (tx_axis_tlast),
    .s_axis_tvalid  (tx_axis_tvalid),
    .s_axis_tready  (tx_axis_tready),
    .m_axis_tdata   (pad_tdata),
    .m_axis_tkeep   (pad_tkeep),
    .m_axis_tlast   (pad_tlast),
    .m_axis_tvalid  (pad_tvalid),
    .m_axis_tready  (pad_tready)
);

ethernet_flow_io ethernet_flow_io_0 (
    .ap_clk                 (ap_clk),
    .ap_rst_n               (ap_rst_n_core),
    .tx_axis_tdata          (pad_tdata),
    .tx_axis_tkeep          (pad_tkeep),
    .tx_axis_tlast          (pad_tlast),
    .tx_axis_tvalid         (pad_tvalid),
    .tx_axis_tready         (pad_tready),
    .rx_axis_tdata          (rx_axis_tdata),
    .rx_axis_tkeep          (rx_axis_tkeep),
    .rx_axis_tlast          (rx_axis_tlast),
    .rx_axis_tvalid         (rx_axis_tvalid),
    .rx_axis_tready         (rx_axis_tready),
    .tx_clk                 (tx_clk),
    .mac_tx_tdata           (mac_tx_tdata),
    .mac_tx_tkeep           (mac_tx_tkeep),
    .mac_tx_tlast           (mac_tx_tlast),
    .mac_tx_tvalid          (fifo_tx_tvalid),
    .mac_tx_tready          (fifo_tx_tready),
    .rx_clk                 (rx_clk),
    .rx_rst_n               (!rx_rst),
    .mac_rx_tdata           (mac_rx_tdata),
    .mac_rx_tkeep           (mac_rx_tkeep),
    .mac_rx_tlast           (mac_rx_tlast),
    .mac_rx_tvalid          (mac_rx_tvalid),
    .filter_enable          (filter_control_r[0]),
    .filter_broadcast       (filter_control_r[1]),
    .filter_all_groups      (filter_control_r[2]),
    .filter_own_address     (filter_own_address_r),
    .filter_group_address   (filter_group_address_r),
    .filter_group_valid     (filter_group_valid_r),
    .fifo_tx_prog_full      (fifo_tx_prog_full),
    .fifo_tx_almost_full    (fifo_tx_almost_full),
    .fifo_tx_prog_empty_t   (fifo_tx_prog_empty_t),
    .fifo_tx_almost_empty_t (fifo_tx_almost_empty_t),
    .fifo_rx_prog_full_r    (fifo_rx_prog_full_r),
    .fifo_rx_almost_full_r  (fifo_rx_almost_full_r),
    .fifo_rx_prog_empty     (fifo_rx_prog_empty),
    .fifo_rx_almost_empty   (fifo_rx_almost_empty),
    .rx_written             (rx_written),
    .rx_dropped             (rx_dropped),
    .rx_filtered            (rx_filtered)
);

ethernet_flow_link ethernet_flow_link_0 (
    .rx_clk                 (rx_clk),
    .rx_rst                 (rx_rst),
    .stat_rx_aligned        (stat_rx_aligned),
    .ctl_rx_enable          (ctl_rx_enable),
    .ctl_rx_force_resync    (ctl_rx_force_resync),
    .ctl_rx_test_pattern    (ctl_rx_test_pattern),
    .tx_clk                 (tx_clk),
    .tx_rst                 (tx_rst),
    .ctl_tx_enable          (ctl_tx_enable),
    .ctl_tx_send_rfi        (ctl_tx_send_rfi),
    .ctl_tx_send_lfi        (ctl_tx_send_lfi),
    .ctl_tx_send_idle       (ctl_tx_send_idle),
    .ctl_tx_test_pattern    (ctl_tx_test_pattern),
    .rx_aligned_t           (rx_aligned_t)
);

// FIFO thresholds and the received pause in the transmit clock domain
wire            fifo_rx_prog_full_t;
wire            fifo_rx_prog_empty_t;
wire [8:0]      stat_rx_pause_req_t;

xpm_cdc_single fifo_rx_prog_full_sync_t (
    .src_in     (fifo_rx_prog_full_r),
    .src_clk    (rx_clk),
    .dest_clk   (tx_clk),
    .dest_out   (fifo_rx_prog_full_t)
);

xpm_cdc_single fifo_rx_prog_empty_sync_t (
    .src_in     (fifo_rx_prog_empty),
    .src_clk    (ap_clk),
    .dest_clk   (tx_clk),
    .dest_out   (fifo_rx_prog_empty_t)
);

xpm_cdc_array_single #(.WIDTH(9)) rx_pause_req_sync (
    .src_in     (stat_rx_pause_req),
    .src_clk    (rx_clk),
    .dest_clk   (tx_clk),
    .dest_out   (stat_rx_pause_req_t)
);

wire            pause_requested;
wire            tx_paused;
wire [31:0]     pause_request_count_t;
wire [31:0]     tx_paused_count_t;
wire [31:0]     tx_paused_cycles_t;

ethernet_flow_pause ethernet_flow_pause_0 (
    .clk                    (tx_clk),
    .rst                    (tx_rst),
    .tx_pause_enable        (tx_pause_enable_t),
    .rx_pause_enable        (rx_pause_enable_t),
    .pfc                    (pfc_t),
    .pfc_priority           (pfc_priority_t),
    .fifo_rx_prog_full      (fifo_rx_prog_full_t),
    .fifo_rx_prog_empty     (fifo_rx_prog_empty_t),
    .stat_rx_pause_req      (stat_rx_pause_req_t),
    .tx_enabled             (ctl_tx_enable),
    .s_tvalid               (fifo_tx_tvalid),
    .s_tready               (fifo_tx_tready),
    .s_tlast                (mac_tx_tlast),
    .m_tvalid               (mac_tx_tvalid),
    .m_tready               (mac_tx_tready),
    .ctl_tx_pause_req       (ctl_tx_pause_req),
    .ctl_tx_pause_enable    (ctl_tx_pause_enable),
    .pause_requested        (pause_requested),
    .tx_paused              (tx_paused),
    .counter_reset          (counter_reset_t),
    .pause_request_count    (pause_request_count_t),
    .tx_paused_count        (tx_paused_count_t),
    .tx_paused_cycles       (tx_paused_cycles_t)
);

`ifndef ETHERNET_FLOW_HW_EMU
cmac_usplus_@@@instance@@@ cmac_usplus_@@@instance@@@_0 (
  .gt_txp_out                           (gt_txp_out),
  .gt_txn_out                           (gt_txn_out),
  .gt_rxp_in                            (gt_rxp_in),
  .gt_rxn_in                            (gt_rxn_in),
  .gt_txusrclk2                         (tx_clk),
  .gt_loopback_in                       (gt_loopback_in),
  .gt_ref_clk_out                       (),
  .gt_rxrecclkout                       (),
  .gt_powergoodout                      (gt_powergood),
  .gtwiz_reset_tx_datapath              (1'b0),
  .gtwiz_reset_rx_datapath              (1'b0),
  .ctl_tx_rsfec_enable                  (rs_fec_t),
  .ctl_rx_rsfec_enable                  (rs_fec_r),
  .ctl_rsfec_ieee_error_indication_mode (1'b0),
  .ctl_rx_rsfec_enable_correction       (rs_fec_r),
  .ctl_rx_rsfec_enable_indication       (rs_fec_r),
  .sys_reset                            (sys_reset),
  .gt_ref_clk_p                         (gt_refclk_@@@instance@@@_p),
  .gt_ref_clk_n                         (gt_refclk_@@@instance@@@_n),
  .init_clk                             (init_clk),
  .rx_axis_tvalid                       (mac_rx_tvalid),
  .rx_axis_tdata                        (mac_rx_tdata),
  .rx_axis_tlast                        (mac_rx_tlast),
  .rx_axis_tkeep                        (mac_rx_tkeep),
  .rx_axis_tuser                        (),
  .rx_preambleout                       (),
  .usr_rx_reset                         (usr_rx_reset),
  .gt_rxusrclk2                         (rx_clk),
  .stat_rx_aligned                      (stat_rx_aligned),
  .stat_rx_aligned_err                  (stat_rx_aligned_err),
  .stat_rx_bad_code                     (stat_rx_bad_code),
  .stat_rx_bad_fcs                      (stat_rx_bad_fcs),
  .stat_rx_block_lock                   (stat_rx_block_lock),
  .stat_rx_fragment                     (stat_rx_fragment),
  .stat_rx_got_signal_os                (stat_rx_got_signal_os),
  .stat_rx_hi_ber                       (stat_rx_hi_ber),
  .stat_rx_jabber                       (stat_rx_jabber),
  .stat_rx_local_fault                  (stat_rx_local_fault),
  .stat_rx_misaligned                   (stat_rx_misaligned),
  .stat_rx_oversize                     (stat_rx_oversize),
  .stat_rx_packet_large                 (stat_rx_packet_large),
  .stat_rx_packet_small                 (stat_rx_packet_small),
  .stat_rx_pause                        (stat_rx_pause),
  .stat_rx_pause_req                    (stat_rx_pause_req),
  .stat_rx_user_pause                   (stat_rx_user_pause),
  // Global and priority pause frames are recognised by their standard destination, type and opcode.
  .ctl_rx_check_etype_gcp               (1'b1),
  .ctl_rx_check_etype_gpp               (1'b0),
  .ctl_rx_check_etype_pcp               (1'b1),
  .ctl_rx_check_etype_ppp               (1'b0),
  .ctl_rx_check_mcast_gcp               (1'b1),
  .ctl_rx_check_mcast_gpp               (1'b0),
  .ctl_rx_check_mcast_pcp               (1'b1),
  .ctl_rx_check_mcast_ppp               (1'b0),
  .ctl_rx_check_opcode_gcp              (1'b1),
  .ctl_rx_check_opcode_gpp              (1'b0),
  .ctl_rx_check_opcode_pcp              (1'b1),
  .ctl_rx_check_opcode_ppp              (1'b0),
  .ctl_rx_check_sa_gcp                  (1'b0),
  .ctl_rx_check_sa_gpp                  (1'b0),
  .ctl_rx_check_sa_pcp                  (1'b0),
  .ctl_rx_check_sa_ppp                  (1'b0),
  .ctl_rx_check_ucast_gcp               (1'b0),
  .ctl_rx_check_ucast_gpp               (1'b0),
  .ctl_rx_check_ucast_pcp               (1'b0),
  .ctl_rx_check_ucast_ppp               (1'b0),
  .ctl_rx_enable_gcp                    (1'b1),
  .ctl_rx_enable_gpp                    (1'b0),
  .ctl_rx_enable_pcp                    (1'b1),
  .ctl_rx_enable_ppp                    (1'b0),
  .ctl_rx_pause_ack                     (9'b0),
  .ctl_rx_pause_enable                  (9'h1ff),
  .ctl_rx_enable                        (ctl_rx_enable),
  .ctl_rx_force_resync                  (ctl_rx_force_resync),
  .ctl_rx_test_pattern                  (ctl_rx_test_pattern),
  .core_rx_reset                        (1'b0),
  .rx_clk                               (rx_clk),
  .stat_rx_remote_fault                 (stat_rx_remote_fault),
  .stat_rx_status                       (stat_rx_status),
  .stat_rx_stomped_fcs                  (stat_rx_stomped_fcs),
  .stat_rx_toolong                      (stat_rx_toolong),
  .stat_rx_total_bytes                  (stat_rx_total_bytes),
  .stat_rx_total_good_bytes             (stat_rx_total_good_bytes),
  .stat_rx_total_good_packets           (stat_rx_total_good_packets),
  .stat_rx_total_packets                (stat_rx_total_packets),
  .stat_rx_undersize                    (stat_rx_undersize),
  .stat_tx_bad_fcs                      (stat_tx_bad_fcs),
  .stat_tx_frame_error                  (stat_tx_frame_error),
  .stat_tx_local_fault                  (stat_tx_local_fault),
  .stat_tx_total_bytes                  (stat_tx_total_bytes),
  .stat_tx_total_good_bytes             (stat_tx_total_good_bytes),
  .stat_tx_total_good_packets           (stat_tx_total_good_packets),
  .stat_tx_total_packets                (stat_tx_total_packets),
  .ctl_tx_enable                        (ctl_tx_enable),
  .ctl_tx_send_idle                     (ctl_tx_send_idle),
  .ctl_tx_send_rfi                      (ctl_tx_send_rfi),
  .ctl_tx_send_lfi                      (ctl_tx_send_lfi),
  .ctl_tx_test_pattern                  (ctl_tx_test_pattern),
  .core_tx_reset                        (1'b0),
  .stat_tx_pause_valid                  (),
  .stat_tx_pause                        (stat_tx_pause),
  .stat_tx_user_pause                   (stat_tx_user_pause),
  .ctl_tx_pause_enable                  (ctl_tx_pause_enable),
  .ctl_tx_pause_quanta0                 (pause_timing_t[15:0]),
  .ctl_tx_pause_quanta1                 (pause_timing_t[15:0]),
  .ctl_tx_pause_quanta2                 (pause_timing_t[15:0]),
  .ctl_tx_pause_quanta3                 (pause_timing_t[15:0]),
  .ctl_tx_pause_quanta4                 (pause_timing_t[15:0]),
  .ctl_tx_pause_quanta5                 (pause_timing_t[15:0]),
  .ctl_tx_pause_quanta6                 (pause_timing_t[15:0]),
  .ctl_tx_pause_quanta7                 (pause_timing_t[15:0]),
  .ctl_tx_pause_quanta8                 (pause_timing_t[15:0]),
  .ctl_tx_pause_refresh_timer0          (pause_timing_t[31:16]),
  .ctl_tx_pause_refresh_timer1          (pause_timing_t[31:16]),
  .ctl_tx_pause_refresh_timer2          (pause_timing_t[31:16]),
  .ctl_tx_pause_refresh_timer3          (pause_timing_t[31:16]),
  .ctl_tx_pause_refresh_timer4          (pause_timing_t[31:16]),
  .ctl_tx_pause_refresh_timer5          (pause_timing_t[31:16]),
  .ctl_tx_pause_refresh_timer6          (pause_timing_t[31:16]),
  .ctl_tx_pause_refresh_timer7          (pause_timing_t[31:16]),
  .ctl_tx_pause_refresh_timer8          (pause_timing_t[31:16]),
  .ctl_tx_pause_req                     (ctl_tx_pause_req),
  .ctl_tx_resend_pause                  (1'b0),
  .tx_axis_tready                       (mac_tx_tready),
  .tx_axis_tvalid                       (mac_tx_tvalid),
  .tx_axis_tdata                        (mac_tx_tdata),
  .tx_axis_tlast                        (mac_tx_tlast),
  .tx_axis_tkeep                        (mac_tx_tkeep),
  .tx_axis_tuser                        (1'b0),
  .tx_ovfout                            (),
  .tx_unfout                            (),
  .tx_preamblein                        (56'b0),
  .usr_tx_reset                         (usr_tx_reset),
  .core_drp_reset                       (1'b0),
  .drp_clk                              (init_clk),
  .drp_addr                             (10'b0),
  .drp_di                               (16'b0),
  .drp_en                               (1'b0),
  .drp_do                               (),
  .drp_rdy                              (),
  .drp_we                               (1'b0)
);
`else
ethernet_flow_cmac_stub #(
    .INSTANCE(@@@instance@@@)
) ethernet_flow_cmac_stub_0 (
  .ap_clk                               (ap_clk),
  .gt_txusrclk2                         (tx_clk),
  .gt_powergoodout                      (gt_powergood),
  .sys_reset                            (sys_reset),
  .rx_axis_tvalid                       (mac_rx_tvalid),
  .rx_axis_tdata                        (mac_rx_tdata),
  .rx_axis_tlast                        (mac_rx_tlast),
  .rx_axis_tkeep                        (mac_rx_tkeep),
  .usr_rx_reset                         (usr_rx_reset),
  .gt_rxusrclk2                         (rx_clk),
  .stat_rx_aligned                      (stat_rx_aligned),
  .stat_rx_aligned_err                  (stat_rx_aligned_err),
  .stat_rx_bad_code                     (stat_rx_bad_code),
  .stat_rx_bad_fcs                      (stat_rx_bad_fcs),
  .stat_rx_block_lock                   (stat_rx_block_lock),
  .stat_rx_fragment                     (stat_rx_fragment),
  .stat_rx_got_signal_os                (stat_rx_got_signal_os),
  .stat_rx_hi_ber                       (stat_rx_hi_ber),
  .stat_rx_jabber                       (stat_rx_jabber),
  .stat_rx_local_fault                  (stat_rx_local_fault),
  .stat_rx_misaligned                   (stat_rx_misaligned),
  .stat_rx_oversize                     (stat_rx_oversize),
  .stat_rx_packet_large                 (stat_rx_packet_large),
  .stat_rx_packet_small                 (stat_rx_packet_small),
  .stat_rx_pause                        (stat_rx_pause),
  .stat_rx_pause_req                    (stat_rx_pause_req),
  .stat_rx_user_pause                   (stat_rx_user_pause),
  .ctl_rx_enable                        (ctl_rx_enable),
  .stat_rx_remote_fault                 (stat_rx_remote_fault),
  .stat_rx_status                       (stat_rx_status),
  .stat_rx_stomped_fcs                  (stat_rx_stomped_fcs),
  .stat_rx_toolong                      (stat_rx_toolong),
  .stat_rx_total_bytes                  (stat_rx_total_bytes),
  .stat_rx_total_good_bytes             (stat_rx_total_good_bytes),
  .stat_rx_total_good_packets           (stat_rx_total_good_packets),
  .stat_rx_total_packets                (stat_rx_total_packets),
  .stat_rx_undersize                    (stat_rx_undersize),
  .stat_tx_bad_fcs                      (stat_tx_bad_fcs),
  .stat_tx_frame_error                  (stat_tx_frame_error),
  .stat_tx_local_fault                  (stat_tx_local_fault),
  .stat_tx_total_bytes                  (stat_tx_total_bytes),
  .stat_tx_total_good_bytes             (stat_tx_total_good_bytes),
  .stat_tx_total_good_packets           (stat_tx_total_good_packets),
  .stat_tx_total_packets                (stat_tx_total_packets),
  .ctl_tx_enable                        (ctl_tx_enable),
  .stat_tx_pause                        (stat_tx_pause),
  .stat_tx_user_pause                   (stat_tx_user_pause),
  .ctl_tx_pause_enable                  (ctl_tx_pause_enable),
  .ctl_tx_pause_req                     (ctl_tx_pause_req),
  .ctl_tx_pause_quanta                  (pause_timing_t[15:0]),
  .ctl_tx_pause_refresh_timer           (pause_timing_t[31:16]),
  .tx_axis_tready                       (mac_tx_tready),
  .tx_axis_tvalid                       (mac_tx_tvalid),
  .tx_axis_tdata                        (mac_tx_tdata),
  .tx_axis_tlast                        (mac_tx_tlast),
  .tx_axis_tkeep                        (mac_tx_tkeep),
  .usr_tx_reset                         (usr_tx_reset)
);
`endif

// link status in the kernel clock domain
wire [11:0]     status_r;
wire [11:0]     status_r_sync;
wire [4:0]      status_t;
wire [4:0]      status_t_sync;
wire [3:0]      gt_powergood_sync;

assign status_r = {
    !usr_rx_reset,
    |stat_rx_pause_req,
    ctl_rx_enable,
    &stat_rx_block_lock,
    stat_rx_got_signal_os,
    stat_rx_local_fault,
    stat_rx_remote_fault,
    stat_rx_hi_ber,
    stat_rx_aligned_err,
    stat_rx_misaligned,
    stat_rx_aligned,
    stat_rx_status
};

assign status_t = {
    !usr_tx_reset,
    pause_requested,
    tx_paused,
    ctl_tx_enable,
    stat_tx_local_fault
};

xpm_cdc_array_single #(.WIDTH(12)) status_sync_0 (
    .src_in     (status_r),
    .src_clk    (rx_clk),
    .dest_clk   (ap_clk),
    .dest_out   (status_r_sync)
);

xpm_cdc_array_single #(.WIDTH(5)) status_sync_1 (
    .src_in     (status_t),
    .src_clk    (tx_clk),
    .dest_clk   (ap_clk),
    .dest_out   (status_t_sync)
);

xpm_cdc_array_single #(.WIDTH(4)) status_sync_2 (
    .src_in     (gt_powergood),
    .src_clk    (init_clk_i),
    .dest_clk   (ap_clk),
    .dest_out   (gt_powergood_sync)
);

assign link_status = {
    14'b0,
    status_r_sync[10],      // bit 17 received pause request
    status_t_sync[3],       // bit 16 pause requested
    status_t_sync[2],       // bit 15 transmitter paused
    status_t_sync[1],       // bit 14 transmitter enabled
    status_r_sync[9],       // bit 13 receiver enabled
    &gt_powergood_sync,     // bit 12 GT power good
    status_t_sync[4],       // bit 11 transmit reset done
    status_r_sync[11],      // bit 10 receive reset done
    status_r_sync[8],       // bit 9 block lock
    status_t_sync[0],       // bit 8 transmit local fault
    status_r_sync[7:0]      // bits 7:0 signal os, local fault, remote fault, hi ber, aligned err, misaligned, aligned, status
};

// FIFO status in the kernel clock domain
wire            fifo_tx_prog_empty;
wire            fifo_tx_almost_empty;
wire            fifo_rx_prog_full;
wire            fifo_rx_almost_full;

xpm_cdc_array_single #(.WIDTH(2)) fifo_status_sync_0 (
    .src_in     ({fifo_tx_almost_empty_t, fifo_tx_prog_empty_t}),
    .src_clk    (tx_clk),
    .dest_clk   (ap_clk),
    .dest_out   ({fifo_tx_almost_empty, fifo_tx_prog_empty})
);

xpm_cdc_array_single #(.WIDTH(2)) fifo_status_sync_1 (
    .src_in     ({fifo_rx_almost_full_r, fifo_rx_prog_full_r}),
    .src_clk    (rx_clk),
    .dest_clk   (ap_clk),
    .dest_out   ({fifo_rx_almost_full, fifo_rx_prog_full})
);

assign fifo_status = {
    fifo_rx_almost_full,
    fifo_rx_prog_full,
    fifo_rx_almost_empty,
    fifo_rx_prog_empty,
    fifo_tx_almost_full,
    fifo_tx_prog_full,
    fifo_tx_almost_empty,
    fifo_tx_prog_empty
};

// counters
wire [31:0]     tx_frames;
wire [31:0]     rx_frames;
wire [23*32-1:0] counters_rx_r;
wire [23*32-1:0] counters_rx;
wire [12*32-1:0] counters_tx_t;
wire [12*32-1:0] counters_tx;
wire [3*32-1:0]  counters_pause_t;
wire [3*32-1:0]  counters_pause;
wire [40*32-1:0] counters;

ethernet_flow_monitor ethernet_flow_monitor_0 (
    .clk                        (ap_clk),
    .rst                        (!ap_rst_n_core),
    .counter_reset              (counter_reset),
    .tx_tvalid                  (tx_axis_tvalid),
    .tx_tready                  (tx_axis_tready),
    .tx_tlast                   (tx_axis_tlast),
    .rx_tvalid                  (rx_axis_tvalid),
    .rx_tready                  (rx_axis_tready),
    .rx_tlast                   (rx_axis_tlast),
    .tx_frames                  (tx_frames),
    .rx_frames                  (rx_frames),
    .rx_clk                     (rx_clk),
    .rx_rst                     (rx_rst),
    .counter_reset_r            (counter_reset_r),
    .rx_dropped                 (rx_dropped),
    .rx_filtered                (rx_filtered),
    .rx_written                 (rx_written),
    .fifo_rx_prog_full          (fifo_rx_prog_full_r),
    .stat_rx_total_packets      (stat_rx_total_packets),
    .stat_rx_total_good_packets (stat_rx_total_good_packets),
    .stat_rx_total_bytes        (stat_rx_total_bytes),
    .stat_rx_total_good_bytes   (stat_rx_total_good_bytes),
    .stat_rx_bad_fcs            (stat_rx_bad_fcs),
    .stat_rx_stomped_fcs        (stat_rx_stomped_fcs),
    .stat_rx_undersize          (stat_rx_undersize),
    .stat_rx_fragment           (stat_rx_fragment),
    .stat_rx_oversize           (stat_rx_oversize),
    .stat_rx_toolong            (stat_rx_toolong),
    .stat_rx_jabber             (stat_rx_jabber),
    .stat_rx_packet_small       (stat_rx_packet_small),
    .stat_rx_packet_large       (stat_rx_packet_large),
    .stat_rx_pause              (stat_rx_pause),
    .stat_rx_user_pause         (stat_rx_user_pause),
    .stat_rx_bad_code           (stat_rx_bad_code),
    .counters_rx                (counters_rx_r),
    .tx_clk                     (tx_clk),
    .tx_rst                     (tx_rst),
    .counter_reset_t            (counter_reset_t),
    .stat_tx_total_packets      (stat_tx_total_packets),
    .stat_tx_total_good_packets (stat_tx_total_good_packets),
    .stat_tx_total_bytes        (stat_tx_total_bytes),
    .stat_tx_total_good_bytes   (stat_tx_total_good_bytes),
    .stat_tx_bad_fcs            (stat_tx_bad_fcs),
    .stat_tx_pause              (stat_tx_pause),
    .stat_tx_user_pause         (stat_tx_user_pause),
    .stat_tx_frame_error        (stat_tx_frame_error),
    .counters_tx                (counters_tx_t)
);

assign counters_pause_t = {pause_request_count_t, tx_paused_cycles_t, tx_paused_count_t};

ethernet_flow_sync_bus #(.WIDTH(23*32)) counters_rx_sync (
    .src_clk    (rx_clk),
    .src_in     (counters_rx_r),
    .dest_clk   (ap_clk),
    .dest_out   (counters_rx)
);

ethernet_flow_sync_bus #(.WIDTH(12*32)) counters_tx_sync (
    .src_clk    (tx_clk),
    .src_in     (counters_tx_t),
    .dest_clk   (ap_clk),
    .dest_out   (counters_tx)
);

ethernet_flow_sync_bus #(.WIDTH(3*32)) counters_pause_sync (
    .src_clk    (tx_clk),
    .src_in     (counters_pause_t),
    .dest_clk   (ap_clk),
    .dest_out   (counters_pause)
);

// Word order of the counter registers from the lowest word:
//   0 tx frames, 1 rx frames, 2 rx dropped frames, 3 tx paused count, 4 tx paused cycles,
//   5 pause request count, 6 pause in flight maximum, 7 rx pause frames, 8 tx pause frames,
//   9 to 27 receive statistics, 28 to 38 transmit statistics, 39 rx filtered frames
assign counters = {
    counters_rx[23*32-1:22*32],
    counters_tx[12*32-1:32],
    counters_rx[22*32-1:3*32],
    counters_tx[31:0],
    counters_rx[3*32-1:32],
    counters_pause,
    counters_rx[31:0],
    rx_frames,
    tx_frames
};

ethernet_flow_configuration ethernet_flow_configuration_0 (
    .configuration      (configuration),
    .fifo_thresholds    (fifo_thresholds)
);

ethernet_flow_control_s_axi #(
    .COUNTER_WORDS      (40),
    .FILTER_GROUPS      (FILTER_GROUPS)
) axi_control_slave (
  .ACLK                 (ap_clk),
  .ARESETn              (ap_rst_n),
  .AWADDR               (s_axi_control_awaddr),
  .AWVALID              (s_axi_control_awvalid),
  .AWREADY              (s_axi_control_awready),
  .WDATA                (s_axi_control_wdata),
  .WSTRB                (s_axi_control_wstrb),
  .WVALID               (s_axi_control_wvalid),
  .WREADY               (s_axi_control_wready),
  .BRESP                (s_axi_control_bresp),
  .BVALID               (s_axi_control_bvalid),
  .BREADY               (s_axi_control_bready),
  .ARADDR               (s_axi_control_araddr),
  .ARVALID              (s_axi_control_arvalid),
  .ARREADY              (s_axi_control_arready),
  .RDATA                (s_axi_control_rdata),
  .RRESP                (s_axi_control_rresp),
  .RVALID               (s_axi_control_rvalid),
  .RREADY               (s_axi_control_rready),
  .core_reset           (core_reset),
  .counter_reset        (counter_reset),
  .control              (control),
  .pause_timing         (pause_timing),
  .filter_control       (filter_control),
  .filter_own_address   (filter_own_address),
  .filter_group_address (filter_group_address),
  .filter_group_valid   (filter_group_valid),
  .configuration        (configuration),
  .fifo_thresholds      (fifo_thresholds),
  .link_status          (link_status),
  .fifo_status          (fifo_status),
  .counters             (counters)
);

endmodule
`default_nettype wire
