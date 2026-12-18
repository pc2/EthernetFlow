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
    output wire          rx_axis_tuser,

    input wire  [511:0]  tx_axis_tdata,
    input wire           tx_axis_tvalid,
    output wire          tx_axis_tready,
    input wire           tx_axis_tlast,
    input wire  [63:0]   tx_axis_tkeep,
    input wire           tx_axis_tuser,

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
wire [3:0]      fec_mode;
wire [13:0]     max_frame;
wire [31:0]     configuration;
wire [31:0]     fifo_thresholds;
wire [31:0]     link_status;
wire [7:0]      fifo_status;

// The MAC behind this kernel as the host reads it, the UltraScale+ CMAC at 100 Gbit/s with RS(528,514) as its only FEC.
localparam [3:0]  MAC_KIND     = 4'd1;
localparam [11:0] LINE_RATE    = 12'd100;
localparam [7:0]  STREAM_BYTES = 8'd64;
localparam [3:0]  FEC_RS528    = 4'd1;
localparam [7:0]  FEC_MODES    = 8'b0000_0011;
localparam [7:0]  PCS_LANES    = 8'd20;
localparam [7:0]  FEC_LANES    = 8'd4;
wire [31:0]     mac_info = {FEC_MODES, STREAM_BYTES, LINE_RATE, MAC_KIND};

// dynamic reconfiguration of the MAC attributes, the register block in the kernel clock and the DRP in the init clock
wire            drp_start;
wire            drp_write;
wire [9:0]      drp_address;
wire [15:0]     drp_write_data;
wire            drp_reset_request;
wire            drp_busy;
wire [15:0]     drp_read_data;
wire            core_drp_reset;
wire [9:0]      drp_addr;
wire [15:0]     drp_di;
wire            drp_en;
wire            drp_we;
wire [15:0]     drp_do;
wire            drp_rdy;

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

// The DRP bridge follows the kernel reset only, a core reset must not cut an attribute access.
wire            ap_rst_n_d;

xpm_cdc_async_rst reset_sync_3 (
    .src_arst   (ap_rst_n),
    .dest_clk   (init_clk_i),
    .dest_arst  (ap_rst_n_d)
);

ethernet_flow_drp ethernet_flow_drp_0 (
    .clk            (ap_clk),
    .rst            (!ap_rst_n),
    .start          (drp_start),
    .write          (drp_write),
    .address        (drp_address),
    .write_data     (drp_write_data),
    .reset_request  (drp_reset_request),
    .busy           (drp_busy),
    .read_data      (drp_read_data),
    .drp_clk        (init_clk_i),
    .drp_rst        (!ap_rst_n_d),
    .core_drp_reset (core_drp_reset),
    .drp_addr       (drp_addr),
    .drp_di         (drp_di),
    .drp_en         (drp_en),
    .drp_we         (drp_we),
    .drp_do         (drp_do),
    .drp_rdy        (drp_rdy)
);

// The CMAC knows no FEC mode besides RS(528,514), the host refuses the others through the supported modes of the MAC register.
// The RS-FEC bit crosses into both MAC clocks on its own, it changes under a core reset.
// The pause settings cross into the transmit clock as one snapshot, so a pause request never takes a class or a pause time that mixes an old and a new setting.
wire            rs_fec = fec_mode == FEC_RS528;
wire            rs_fec_t;
wire            rs_fec_r;
wire [5:0]      pause_control_t;
wire [31:0]     pause_timing_t;
wire            counter_reset_t;
wire            counter_reset_r;

xpm_cdc_single rs_fec_sync_t (
    .src_in     (rs_fec),
    .src_clk    (ap_clk),
    .dest_clk   (tx_clk),
    .dest_out   (rs_fec_t)
);

xpm_cdc_single rs_fec_sync_r (
    .src_in     (rs_fec),
    .src_clk    (ap_clk),
    .dest_clk   (rx_clk),
    .dest_out   (rs_fec_r)
);

ethernet_flow_sync_bus #(.WIDTH(38)) pause_sync (
    .src_clk    (ap_clk),
    .src_in     ({pause_timing, control[7:2]}),
    .dest_clk   (tx_clk),
    .dest_out   ({pause_timing_t, pause_control_t})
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

wire            rx_pause_enable_t = pause_control_t[0];
wire            tx_pause_enable_t = pause_control_t[1];
wire [2:0]      pfc_priority_t = pause_control_t[4:2];
wire            pfc_t = pause_control_t[5];
wire [11:0]     gt_loopback_in = control[1] ? {4{3'b010}} : 12'b0;

// MAC stream signals
wire [511:0]    mac_tx_tdata;
wire [63:0]     mac_tx_tkeep;
wire            mac_tx_tlast;
wire            mac_tx_tuser;
wire            fifo_tx_tvalid;
wire            fifo_tx_tready;
wire            mac_tx_tvalid;
wire            mac_tx_tready;

wire [511:0]    mac_rx_tdata;
wire [63:0]     mac_rx_tkeep;
wire            mac_rx_tlast;
wire            mac_rx_tuser;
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
// The MAC turns received global and priority pause frames into pause requests, the hw_emu stub follows the same enables.
wire            ctl_rx_enable_gpp = 1'b1;
wire            ctl_rx_enable_ppp = 1'b1;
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
wire            stat_tx_unicast;
wire            stat_tx_multicast;
wire            stat_tx_broadcast;
wire            stat_tx_vlan;
wire            stat_tx_packet_small;
wire            stat_tx_packet_large;
wire [8:0]      stat_tx_pause_valid;
wire            tx_ovfout;
wire            tx_unfout;
wire            stat_rx_unicast;
wire            stat_rx_multicast;
wire            stat_rx_broadcast;
wire            stat_rx_vlan;
wire            stat_rx_packet_bad_fcs;
wire            stat_rx_truncated;
wire            stat_rx_bad_preamble;
wire            stat_rx_bad_sfd;
wire            stat_rx_inrangeerr;
wire [8:0]      stat_rx_pause_valid;
wire [9*16-1:0] stat_rx_pause_quanta;
wire            stat_rx_received_local_fault;
wire            stat_rx_internal_local_fault;
wire [19:0]     stat_rx_synced_err;
wire [19:0]     stat_rx_mf_err;
wire [19:0]     stat_rx_mf_len_err;
wire [19:0]     stat_rx_mf_repeat_err;
// Per PCS lane, the BIP-8 errors, the sync header errors with their valid flags and the number of the PCS lane each received lane carries.
wire [19:0]     stat_rx_bip_err;
wire [39:0]     stat_rx_framing_err;
wire [19:0]     stat_rx_framing_err_valid;
wire [99:0]     stat_rx_pcsl_number;
wire            stat_rx_rsfec_cw_inc;
wire            stat_rx_rsfec_corrected_cw_inc;
wire            stat_rx_rsfec_uncorrected_cw_inc;
wire [11:0]     stat_rx_rsfec_err_count;
wire            stat_rx_rsfec_hi_ser;
wire            stat_rx_rsfec_lane_alignment_status;
wire [3:0]      stat_rx_rsfec_am_lock;

// data path
wire [511:0]    pad_tdata;
wire [63:0]     pad_tkeep;
wire            pad_tlast;
wire            pad_tvalid;
wire            pad_tready;
wire [511:0]    guard_tdata;
wire [63:0]     guard_tkeep;
wire            guard_tlast;
wire            guard_tuser;
wire            guard_tvalid;
wire            guard_tready;
wire            tx_oversize;
wire            tx_foreign_source;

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
wire            rx_cut;
wire            rx_filtered;
wire [31:0]     tx_fifo_count;
wire [31:0]     rx_fifo_count;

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

// Both streams pass a register slice at the kernel boundary, so the paths to and from the application run from register to register.
wire [511:0]    slice_tdata;
wire [63:0]     slice_tkeep;
wire            slice_tlast;
wire            slice_tuser;
wire            slice_tvalid;
wire            slice_tready;
wire [511:0]    fifo_rx_tdata;
wire [63:0]     fifo_rx_tkeep;
wire            fifo_rx_tlast;
wire            fifo_rx_tuser;
wire            fifo_rx_tvalid;
wire            fifo_rx_tready;

ethernet_flow_register_slice #(
    .WIDTH          (578)
) tx_slice (
    .clk            (ap_clk),
    .rst_n          (ap_rst_n_core),
    .s_data         ({tx_axis_tuser, tx_axis_tlast, tx_axis_tkeep, tx_axis_tdata}),
    .s_valid        (tx_axis_tvalid),
    .s_ready        (tx_axis_tready),
    .m_data         ({slice_tuser, slice_tlast, slice_tkeep, slice_tdata}),
    .m_valid        (slice_tvalid),
    .m_ready        (slice_tready)
);

ethernet_flow_register_slice #(
    .WIDTH          (578)
) rx_slice (
    .clk            (ap_clk),
    .rst_n          (ap_rst_n_core),
    .s_data         ({fifo_rx_tuser, fifo_rx_tlast, fifo_rx_tkeep, fifo_rx_tdata}),
    .s_valid        (fifo_rx_tvalid),
    .s_ready        (fifo_rx_tready),
    .m_data         ({rx_axis_tuser, rx_axis_tlast, rx_axis_tkeep, rx_axis_tdata}),
    .m_valid        (rx_axis_tvalid),
    .m_ready        (rx_axis_tready)
);

ethernet_flow_padding ethernet_flow_padding_0 (
    .clk            (ap_clk),
    .rst_n          (ap_rst_n_core),
    .s_axis_tdata   (slice_tdata),
    .s_axis_tkeep   (slice_tkeep),
    .s_axis_tlast   (slice_tlast),
    .s_axis_tvalid  (slice_tvalid),
    .s_axis_tready  (slice_tready),
    .m_axis_tdata   (pad_tdata),
    .m_axis_tkeep   (pad_tkeep),
    .m_axis_tlast   (pad_tlast),
    .m_axis_tvalid  (pad_tvalid),
    .m_axis_tready  (pad_tready)
);

// The padding passes every beat in the same cycle, so the error mark of the application bypasses it.
// The TX FIFO starts a frame before its last beat when it runs almost full, so the Makefile keeps it at twice the largest transmit limit at least.
ethernet_flow_tx_guard ethernet_flow_tx_guard_0 (
    .clk            (ap_clk),
    .rst_n          (ap_rst_n_core),
    .max_frame      (max_frame),
    .own_address    (filter_own_address),
    .s_axis_tdata   (pad_tdata),
    .s_axis_tkeep   (pad_tkeep),
    .s_axis_tlast   (pad_tlast),
    .s_axis_tuser   (slice_tuser),
    .s_axis_tvalid  (pad_tvalid),
    .s_axis_tready  (pad_tready),
    .m_axis_tdata   (guard_tdata),
    .m_axis_tkeep   (guard_tkeep),
    .m_axis_tlast   (guard_tlast),
    .m_axis_tuser   (guard_tuser),
    .m_axis_tvalid  (guard_tvalid),
    .m_axis_tready  (guard_tready),
    .oversize       (tx_oversize),
    .foreign_source (tx_foreign_source)
);

ethernet_flow_io ethernet_flow_io_0 (
    .ap_clk                 (ap_clk),
    .ap_rst_n               (ap_rst_n_core),
    .tx_axis_tdata          (guard_tdata),
    .tx_axis_tkeep          (guard_tkeep),
    .tx_axis_tlast          (guard_tlast),
    .tx_axis_tuser          (guard_tuser),
    .tx_axis_tvalid         (guard_tvalid),
    .tx_axis_tready         (guard_tready),
    .rx_axis_tdata          (fifo_rx_tdata),
    .rx_axis_tkeep          (fifo_rx_tkeep),
    .rx_axis_tlast          (fifo_rx_tlast),
    .rx_axis_tuser          (fifo_rx_tuser),
    .rx_axis_tvalid         (fifo_rx_tvalid),
    .rx_axis_tready         (fifo_rx_tready),
    .tx_clk                 (tx_clk),
    .mac_tx_tdata           (mac_tx_tdata),
    .mac_tx_tkeep           (mac_tx_tkeep),
    .mac_tx_tlast           (mac_tx_tlast),
    .mac_tx_tuser           (mac_tx_tuser),
    .mac_tx_tvalid          (fifo_tx_tvalid),
    .mac_tx_tready          (fifo_tx_tready),
    .rx_clk                 (rx_clk),
    .rx_rst_n               (!rx_rst),
    .mac_rx_tdata           (mac_rx_tdata),
    .mac_rx_tkeep           (mac_rx_tkeep),
    .mac_rx_tlast           (mac_rx_tlast),
    .mac_rx_tuser           (mac_rx_tuser),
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
    .tx_fifo_count          (tx_fifo_count),
    .rx_fifo_count          (rx_fifo_count),
    .rx_written             (rx_written),
    .rx_dropped             (rx_dropped),
    .rx_cut                 (rx_cut),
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
wire [63:0]     tx_paused_cycles_t;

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
  .rx_axis_tuser                        (mac_rx_tuser),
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
  .stat_rx_unicast                      (stat_rx_unicast),
  .stat_rx_multicast                    (stat_rx_multicast),
  .stat_rx_broadcast                    (stat_rx_broadcast),
  .stat_rx_vlan                         (stat_rx_vlan),
  .stat_rx_packet_bad_fcs               (stat_rx_packet_bad_fcs),
  .stat_rx_truncated                    (stat_rx_truncated),
  .stat_rx_bad_preamble                 (stat_rx_bad_preamble),
  .stat_rx_bad_sfd                      (stat_rx_bad_sfd),
  .stat_rx_inrangeerr                   (stat_rx_inrangeerr),
  .stat_rx_pause_valid                  (stat_rx_pause_valid),
  .stat_rx_pause_quanta0                (stat_rx_pause_quanta[0 +: 16]),
  .stat_rx_pause_quanta1                (stat_rx_pause_quanta[16 +: 16]),
  .stat_rx_pause_quanta2                (stat_rx_pause_quanta[32 +: 16]),
  .stat_rx_pause_quanta3                (stat_rx_pause_quanta[48 +: 16]),
  .stat_rx_pause_quanta4                (stat_rx_pause_quanta[64 +: 16]),
  .stat_rx_pause_quanta5                (stat_rx_pause_quanta[80 +: 16]),
  .stat_rx_pause_quanta6                (stat_rx_pause_quanta[96 +: 16]),
  .stat_rx_pause_quanta7                (stat_rx_pause_quanta[112 +: 16]),
  .stat_rx_pause_quanta8                (stat_rx_pause_quanta[128 +: 16]),
  .stat_rx_received_local_fault         (stat_rx_received_local_fault),
  .stat_rx_internal_local_fault         (stat_rx_internal_local_fault),
  .stat_rx_synced_err                   (stat_rx_synced_err),
  .stat_rx_mf_err                       (stat_rx_mf_err),
  .stat_rx_mf_len_err                   (stat_rx_mf_len_err),
  .stat_rx_mf_repeat_err                (stat_rx_mf_repeat_err),
  .stat_rx_bip_err_0                    (stat_rx_bip_err[0]),
  .stat_rx_bip_err_1                    (stat_rx_bip_err[1]),
  .stat_rx_bip_err_2                    (stat_rx_bip_err[2]),
  .stat_rx_bip_err_3                    (stat_rx_bip_err[3]),
  .stat_rx_bip_err_4                    (stat_rx_bip_err[4]),
  .stat_rx_bip_err_5                    (stat_rx_bip_err[5]),
  .stat_rx_bip_err_6                    (stat_rx_bip_err[6]),
  .stat_rx_bip_err_7                    (stat_rx_bip_err[7]),
  .stat_rx_bip_err_8                    (stat_rx_bip_err[8]),
  .stat_rx_bip_err_9                    (stat_rx_bip_err[9]),
  .stat_rx_bip_err_10                   (stat_rx_bip_err[10]),
  .stat_rx_bip_err_11                   (stat_rx_bip_err[11]),
  .stat_rx_bip_err_12                   (stat_rx_bip_err[12]),
  .stat_rx_bip_err_13                   (stat_rx_bip_err[13]),
  .stat_rx_bip_err_14                   (stat_rx_bip_err[14]),
  .stat_rx_bip_err_15                   (stat_rx_bip_err[15]),
  .stat_rx_bip_err_16                   (stat_rx_bip_err[16]),
  .stat_rx_bip_err_17                   (stat_rx_bip_err[17]),
  .stat_rx_bip_err_18                   (stat_rx_bip_err[18]),
  .stat_rx_bip_err_19                   (stat_rx_bip_err[19]),
  .stat_rx_framing_err_0                (stat_rx_framing_err[0 +: 2]),
  .stat_rx_framing_err_1                (stat_rx_framing_err[2 +: 2]),
  .stat_rx_framing_err_2                (stat_rx_framing_err[4 +: 2]),
  .stat_rx_framing_err_3                (stat_rx_framing_err[6 +: 2]),
  .stat_rx_framing_err_4                (stat_rx_framing_err[8 +: 2]),
  .stat_rx_framing_err_5                (stat_rx_framing_err[10 +: 2]),
  .stat_rx_framing_err_6                (stat_rx_framing_err[12 +: 2]),
  .stat_rx_framing_err_7                (stat_rx_framing_err[14 +: 2]),
  .stat_rx_framing_err_8                (stat_rx_framing_err[16 +: 2]),
  .stat_rx_framing_err_9                (stat_rx_framing_err[18 +: 2]),
  .stat_rx_framing_err_10               (stat_rx_framing_err[20 +: 2]),
  .stat_rx_framing_err_11               (stat_rx_framing_err[22 +: 2]),
  .stat_rx_framing_err_12               (stat_rx_framing_err[24 +: 2]),
  .stat_rx_framing_err_13               (stat_rx_framing_err[26 +: 2]),
  .stat_rx_framing_err_14               (stat_rx_framing_err[28 +: 2]),
  .stat_rx_framing_err_15               (stat_rx_framing_err[30 +: 2]),
  .stat_rx_framing_err_16               (stat_rx_framing_err[32 +: 2]),
  .stat_rx_framing_err_17               (stat_rx_framing_err[34 +: 2]),
  .stat_rx_framing_err_18               (stat_rx_framing_err[36 +: 2]),
  .stat_rx_framing_err_19               (stat_rx_framing_err[38 +: 2]),
  .stat_rx_framing_err_valid_0          (stat_rx_framing_err_valid[0]),
  .stat_rx_framing_err_valid_1          (stat_rx_framing_err_valid[1]),
  .stat_rx_framing_err_valid_2          (stat_rx_framing_err_valid[2]),
  .stat_rx_framing_err_valid_3          (stat_rx_framing_err_valid[3]),
  .stat_rx_framing_err_valid_4          (stat_rx_framing_err_valid[4]),
  .stat_rx_framing_err_valid_5          (stat_rx_framing_err_valid[5]),
  .stat_rx_framing_err_valid_6          (stat_rx_framing_err_valid[6]),
  .stat_rx_framing_err_valid_7          (stat_rx_framing_err_valid[7]),
  .stat_rx_framing_err_valid_8          (stat_rx_framing_err_valid[8]),
  .stat_rx_framing_err_valid_9          (stat_rx_framing_err_valid[9]),
  .stat_rx_framing_err_valid_10         (stat_rx_framing_err_valid[10]),
  .stat_rx_framing_err_valid_11         (stat_rx_framing_err_valid[11]),
  .stat_rx_framing_err_valid_12         (stat_rx_framing_err_valid[12]),
  .stat_rx_framing_err_valid_13         (stat_rx_framing_err_valid[13]),
  .stat_rx_framing_err_valid_14         (stat_rx_framing_err_valid[14]),
  .stat_rx_framing_err_valid_15         (stat_rx_framing_err_valid[15]),
  .stat_rx_framing_err_valid_16         (stat_rx_framing_err_valid[16]),
  .stat_rx_framing_err_valid_17         (stat_rx_framing_err_valid[17]),
  .stat_rx_framing_err_valid_18         (stat_rx_framing_err_valid[18]),
  .stat_rx_framing_err_valid_19         (stat_rx_framing_err_valid[19]),
  .stat_rx_pcsl_number_0                (stat_rx_pcsl_number[0 +: 5]),
  .stat_rx_pcsl_number_1                (stat_rx_pcsl_number[5 +: 5]),
  .stat_rx_pcsl_number_2                (stat_rx_pcsl_number[10 +: 5]),
  .stat_rx_pcsl_number_3                (stat_rx_pcsl_number[15 +: 5]),
  .stat_rx_pcsl_number_4                (stat_rx_pcsl_number[20 +: 5]),
  .stat_rx_pcsl_number_5                (stat_rx_pcsl_number[25 +: 5]),
  .stat_rx_pcsl_number_6                (stat_rx_pcsl_number[30 +: 5]),
  .stat_rx_pcsl_number_7                (stat_rx_pcsl_number[35 +: 5]),
  .stat_rx_pcsl_number_8                (stat_rx_pcsl_number[40 +: 5]),
  .stat_rx_pcsl_number_9                (stat_rx_pcsl_number[45 +: 5]),
  .stat_rx_pcsl_number_10               (stat_rx_pcsl_number[50 +: 5]),
  .stat_rx_pcsl_number_11               (stat_rx_pcsl_number[55 +: 5]),
  .stat_rx_pcsl_number_12               (stat_rx_pcsl_number[60 +: 5]),
  .stat_rx_pcsl_number_13               (stat_rx_pcsl_number[65 +: 5]),
  .stat_rx_pcsl_number_14               (stat_rx_pcsl_number[70 +: 5]),
  .stat_rx_pcsl_number_15               (stat_rx_pcsl_number[75 +: 5]),
  .stat_rx_pcsl_number_16               (stat_rx_pcsl_number[80 +: 5]),
  .stat_rx_pcsl_number_17               (stat_rx_pcsl_number[85 +: 5]),
  .stat_rx_pcsl_number_18               (stat_rx_pcsl_number[90 +: 5]),
  .stat_rx_pcsl_number_19               (stat_rx_pcsl_number[95 +: 5]),
  .stat_rx_rsfec_cw_inc                 (stat_rx_rsfec_cw_inc),
  .stat_rx_rsfec_corrected_cw_inc       (stat_rx_rsfec_corrected_cw_inc),
  .stat_rx_rsfec_uncorrected_cw_inc     (stat_rx_rsfec_uncorrected_cw_inc),
  .stat_rx_rsfec_hi_ser                 (stat_rx_rsfec_hi_ser),
  .stat_rx_rsfec_lane_alignment_status  (stat_rx_rsfec_lane_alignment_status),
  .stat_rx_rsfec_err_count0_inc         (stat_rx_rsfec_err_count[0 +: 3]),
  .stat_rx_rsfec_err_count1_inc         (stat_rx_rsfec_err_count[3 +: 3]),
  .stat_rx_rsfec_err_count2_inc         (stat_rx_rsfec_err_count[6 +: 3]),
  .stat_rx_rsfec_err_count3_inc         (stat_rx_rsfec_err_count[9 +: 3]),
  .stat_rx_rsfec_am_lock0               (stat_rx_rsfec_am_lock[0]),
  .stat_rx_rsfec_am_lock1               (stat_rx_rsfec_am_lock[1]),
  .stat_rx_rsfec_am_lock2               (stat_rx_rsfec_am_lock[2]),
  .stat_rx_rsfec_am_lock3               (stat_rx_rsfec_am_lock[3]),
  .stat_tx_unicast                      (stat_tx_unicast),
  .stat_tx_multicast                    (stat_tx_multicast),
  .stat_tx_broadcast                    (stat_tx_broadcast),
  .stat_tx_vlan                         (stat_tx_vlan),
  .stat_tx_packet_small                 (stat_tx_packet_small),
  .stat_tx_packet_large                 (stat_tx_packet_large),
  // A pause frame acts only through the pause packet checks, global (gpp) and priority (ppp), which match the standard destination, type and opcode of the IP configuration.
  // The control packet checks (gcp, pcp) only keep MAC control frames out of the receive stream.
  .ctl_rx_check_etype_gcp               (1'b1),
  .ctl_rx_check_etype_gpp               (1'b1),
  .ctl_rx_check_etype_pcp               (1'b1),
  .ctl_rx_check_etype_ppp               (1'b1),
  .ctl_rx_check_mcast_gcp               (1'b1),
  .ctl_rx_check_mcast_gpp               (1'b1),
  .ctl_rx_check_mcast_pcp               (1'b1),
  .ctl_rx_check_mcast_ppp               (1'b1),
  .ctl_rx_check_opcode_gcp              (1'b1),
  .ctl_rx_check_opcode_gpp              (1'b1),
  .ctl_rx_check_opcode_pcp              (1'b1),
  .ctl_rx_check_opcode_ppp              (1'b1),
  .ctl_rx_check_sa_gcp                  (1'b0),
  .ctl_rx_check_sa_gpp                  (1'b0),
  .ctl_rx_check_sa_pcp                  (1'b0),
  .ctl_rx_check_sa_ppp                  (1'b0),
  .ctl_rx_check_ucast_gcp               (1'b0),
  .ctl_rx_check_ucast_gpp               (1'b0),
  .ctl_rx_check_ucast_pcp               (1'b0),
  .ctl_rx_check_ucast_ppp               (1'b0),
  .ctl_rx_enable_gcp                    (1'b1),
  .ctl_rx_enable_gpp                    (ctl_rx_enable_gpp),
  .ctl_rx_enable_pcp                    (1'b1),
  .ctl_rx_enable_ppp                    (ctl_rx_enable_ppp),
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
  .stat_tx_pause_valid                  (stat_tx_pause_valid),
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
  .tx_axis_tuser                        (mac_tx_tuser && mac_tx_tlast),
  .tx_ovfout                            (tx_ovfout),
  .tx_unfout                            (tx_unfout),
  .tx_preamblein                        (56'b0),
  .usr_tx_reset                         (usr_tx_reset),
  .core_drp_reset                       (core_drp_reset),
  .drp_clk                              (init_clk),
  .drp_addr                             (drp_addr),
  .drp_di                               (drp_di),
  .drp_en                               (drp_en),
  .drp_do                               (drp_do),
  .drp_rdy                              (drp_rdy),
  .drp_we                               (drp_we)
);
`else
ethernet_flow_cmac_stub #(
    .INSTANCE(@@@instance@@@),
    .OWN_ADDRESS(`ETHERNET_FLOW_OWN_ADDRESS_@@@instance@@@)
) ethernet_flow_cmac_stub_0 (
  .ap_clk                               (ap_clk),
  .gt_txusrclk2                         (tx_clk),
  .gt_powergoodout                      (gt_powergood),
  .sys_reset                            (sys_reset),
  .rx_axis_tvalid                       (mac_rx_tvalid),
  .rx_axis_tdata                        (mac_rx_tdata),
  .rx_axis_tlast                        (mac_rx_tlast),
  .rx_axis_tkeep                        (mac_rx_tkeep),
  .rx_axis_tuser                        (mac_rx_tuser),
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
  .stat_rx_pause_valid                  (stat_rx_pause_valid),
  .stat_rx_pause_quanta                 (stat_rx_pause_quanta),
  .stat_rx_unicast                      (stat_rx_unicast),
  .stat_rx_multicast                    (stat_rx_multicast),
  .stat_rx_broadcast                    (stat_rx_broadcast),
  .stat_rx_vlan                         (stat_rx_vlan),
  .stat_tx_unicast                      (stat_tx_unicast),
  .stat_tx_multicast                    (stat_tx_multicast),
  .stat_tx_broadcast                    (stat_tx_broadcast),
  .stat_tx_vlan                         (stat_tx_vlan),
  .stat_tx_pause_valid                  (stat_tx_pause_valid),
  .core_drp_reset                       (core_drp_reset),
  .drp_addr                             (drp_addr),
  .drp_di                               (drp_di),
  .drp_en                               (drp_en),
  .drp_we                               (drp_we),
  .drp_do                               (drp_do),
  .drp_rdy                              (drp_rdy),
  .ctl_rx_enable_gpp                    (ctl_rx_enable_gpp),
  .ctl_rx_enable_ppp                    (ctl_rx_enable_ppp),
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
  .tx_axis_tuser                        (mac_tx_tuser && mac_tx_tlast),
  .usr_tx_reset                         (usr_tx_reset)
);

// The emulated link has no line coding, no RS-FEC and no bit errors.
assign stat_tx_packet_small = 1'b0;
assign stat_tx_packet_large = 1'b0;
assign tx_ovfout = 1'b0;
assign tx_unfout = 1'b0;
assign stat_rx_packet_bad_fcs = 1'b0;
assign stat_rx_truncated = 1'b0;
assign stat_rx_bad_preamble = 1'b0;
assign stat_rx_bad_sfd = 1'b0;
assign stat_rx_inrangeerr = 1'b0;
assign stat_rx_received_local_fault = 1'b0;
assign stat_rx_internal_local_fault = 1'b0;
assign stat_rx_synced_err = 20'b0;
assign stat_rx_mf_err = 20'b0;
assign stat_rx_mf_len_err = 20'b0;
assign stat_rx_mf_repeat_err = 20'b0;
assign stat_rx_bip_err = 20'b0;
assign stat_rx_framing_err = 40'b0;
assign stat_rx_framing_err_valid = 20'b0;
assign stat_rx_pcsl_number = 100'b0;
assign stat_rx_rsfec_cw_inc = 1'b0;
assign stat_rx_rsfec_corrected_cw_inc = 1'b0;
assign stat_rx_rsfec_uncorrected_cw_inc = 1'b0;
assign stat_rx_rsfec_err_count = 12'b0;
assign stat_rx_rsfec_hi_ser = 1'b0;
assign stat_rx_rsfec_lane_alignment_status = 1'b0;
assign stat_rx_rsfec_am_lock = 4'b0;
`endif

// link status in the kernel clock domain
wire [16:0]     status_r;
wire [16:0]     status_r_sync;
wire [4:0]      status_t;
wire [4:0]      status_t_sync;
wire [3:0]      gt_powergood_sync;

assign status_r = {
    stat_rx_rsfec_hi_ser,
    &stat_rx_rsfec_am_lock,
    stat_rx_rsfec_lane_alignment_status,
    stat_rx_internal_local_fault,
    stat_rx_received_local_fault,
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

xpm_cdc_array_single #(.WIDTH(17)) status_sync_0 (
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
    9'b0,
    status_r_sync[16],      // bit 22 RS-FEC high symbol error rate
    status_r_sync[15],      // bit 21 RS-FEC alignment marker lock on all lanes
    status_r_sync[14],      // bit 20 RS-FEC lanes aligned
    status_r_sync[13],      // bit 19 internal local fault
    status_r_sync[12],      // bit 18 received local fault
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

// counters, the monitor defines the word order of every bus
localparam integer COUNTER_WORDS_K = 7;
localparam integer COUNTER_WORDS_TX = 40;
localparam integer COUNTER_WORDS_RX = 135;
localparam integer COUNTER_WORDS_KERNEL = 3;
localparam integer COUNTER_WORDS = COUNTER_WORDS_K + COUNTER_WORDS_TX + COUNTER_WORDS_RX + COUNTER_WORDS_KERNEL;

wire [COUNTER_WORDS_K*32-1:0]  counters_k;
wire [COUNTER_WORDS_KERNEL*32-1:0] counters_kernel;
wire [COUNTER_WORDS_TX*32-1:0] counters_tx_t;
wire [COUNTER_WORDS_TX*32-1:0] counters_tx;
wire [COUNTER_WORDS_RX*32-1:0] counters_rx_r;
wire [COUNTER_WORDS_RX*32-1:0] counters_rx;
wire [COUNTER_WORDS*32-1:0]    counters;

ethernet_flow_monitor ethernet_flow_monitor_0 (
    .clk                            (ap_clk),
    .rst                            (!ap_rst_n_core),
    .counter_reset                  (counter_reset),
    .tx_tvalid                      (tx_axis_tvalid),
    .tx_tready                      (tx_axis_tready),
    .tx_tlast                       (tx_axis_tlast),
    .rx_tvalid                      (rx_axis_tvalid),
    .rx_tready                      (rx_axis_tready),
    .rx_tlast                       (rx_axis_tlast),
    .rx_tuser                       (rx_axis_tuser),
    .tx_oversize                    (tx_oversize),
    .tx_foreign_source              (tx_foreign_source),
    .tx_fifo_count                  (tx_fifo_count),
    .counters_k                     (counters_k),
    .counters_kernel                (counters_kernel),
    .tx_clk                         (tx_clk),
    .tx_rst                         (tx_rst),
    .counter_reset_t                (counter_reset_t),
    .mac_tx_tvalid                  (mac_tx_tvalid),
    .mac_tx_tready                  (mac_tx_tready),
    .mac_tx_tlast                   (mac_tx_tlast),
    .tx_ovfout                      (tx_ovfout),
    .tx_unfout                      (tx_unfout),
    .stat_tx_total_packets          (stat_tx_total_packets),
    .stat_tx_total_good_packets     (stat_tx_total_good_packets),
    .stat_tx_total_bytes            (stat_tx_total_bytes),
    .stat_tx_total_good_bytes       (stat_tx_total_good_bytes),
    .stat_tx_unicast                (stat_tx_unicast),
    .stat_tx_multicast              (stat_tx_multicast),
    .stat_tx_broadcast              (stat_tx_broadcast),
    .stat_tx_vlan                   (stat_tx_vlan),
    .stat_tx_pause                  (stat_tx_pause),
    .stat_tx_user_pause             (stat_tx_user_pause),
    .stat_tx_pause_valid            (stat_tx_pause_valid),
    .stat_tx_bad_fcs                (stat_tx_bad_fcs),
    .stat_tx_frame_error            (stat_tx_frame_error),
    .stat_tx_packet_small           (stat_tx_packet_small),
    .stat_tx_packet_large           (stat_tx_packet_large),
    .stat_tx_local_fault            (stat_tx_local_fault),
    .tx_paused_count                (tx_paused_count_t),
    .tx_paused_cycles               (tx_paused_cycles_t),
    .pause_request_count            (pause_request_count_t),
    .counters_tx                    (counters_tx_t),
    .rx_clk                         (rx_clk),
    .rx_rst                         (rx_rst),
    .counter_reset_r                (counter_reset_r),
    .rx_dropped                     (rx_dropped),
    .rx_cut                         (rx_cut),
    .rx_filtered                    (rx_filtered),
    .rx_written                     (rx_written),
    .fifo_rx_prog_full              (fifo_rx_prog_full_r),
    .rx_fifo_count                  (rx_fifo_count),
    .stat_rx_total_packets          (stat_rx_total_packets),
    .stat_rx_total_good_packets     (stat_rx_total_good_packets),
    .stat_rx_total_bytes            (stat_rx_total_bytes),
    .stat_rx_total_good_bytes       (stat_rx_total_good_bytes),
    .stat_rx_unicast                (stat_rx_unicast),
    .stat_rx_multicast              (stat_rx_multicast),
    .stat_rx_broadcast              (stat_rx_broadcast),
    .stat_rx_vlan                   (stat_rx_vlan),
    .stat_rx_bad_fcs                (stat_rx_bad_fcs),
    .stat_rx_stomped_fcs            (stat_rx_stomped_fcs),
    .stat_rx_packet_bad_fcs         (stat_rx_packet_bad_fcs),
    .stat_rx_undersize              (stat_rx_undersize),
    .stat_rx_fragment               (stat_rx_fragment),
    .stat_rx_oversize               (stat_rx_oversize),
    .stat_rx_toolong                (stat_rx_toolong),
    .stat_rx_jabber                 (stat_rx_jabber),
    .stat_rx_packet_small           (stat_rx_packet_small),
    .stat_rx_packet_large           (stat_rx_packet_large),
    .stat_rx_truncated              (stat_rx_truncated),
    .stat_rx_bad_code               (stat_rx_bad_code),
    .stat_rx_bad_preamble           (stat_rx_bad_preamble),
    .stat_rx_bad_sfd                (stat_rx_bad_sfd),
    .stat_rx_inrangeerr             (stat_rx_inrangeerr),
    .stat_rx_pause                  (stat_rx_pause),
    .stat_rx_user_pause             (stat_rx_user_pause),
    .stat_rx_pause_valid            (stat_rx_pause_valid),
    .stat_rx_pause_quanta           (stat_rx_pause_quanta),
    .stat_rx_aligned                (stat_rx_aligned),
    .stat_rx_status                 (stat_rx_status),
    .stat_rx_block_lock             (stat_rx_block_lock),
    .stat_rx_synced_err             (stat_rx_synced_err),
    .stat_rx_aligned_err            (stat_rx_aligned_err),
    .stat_rx_misaligned             (stat_rx_misaligned),
    .stat_rx_hi_ber                 (stat_rx_hi_ber),
    .stat_rx_local_fault            (stat_rx_local_fault),
    .stat_rx_remote_fault           (stat_rx_remote_fault),
    .stat_rx_received_local_fault   (stat_rx_received_local_fault),
    .stat_rx_internal_local_fault   (stat_rx_internal_local_fault),
    .stat_rx_mf_err                 (stat_rx_mf_err),
    .stat_rx_mf_len_err             (stat_rx_mf_len_err),
    .stat_rx_mf_repeat_err          (stat_rx_mf_repeat_err),
    .stat_rx_bip_err                (stat_rx_bip_err),
    .stat_rx_framing_err            (stat_rx_framing_err),
    .stat_rx_framing_err_valid      (stat_rx_framing_err_valid),
    .stat_rx_pcsl_number            (stat_rx_pcsl_number),
    .stat_rx_rsfec_cw_inc           (stat_rx_rsfec_cw_inc),
    .stat_rx_rsfec_corrected_cw_inc (stat_rx_rsfec_corrected_cw_inc),
    .stat_rx_rsfec_uncorrected_cw_inc (stat_rx_rsfec_uncorrected_cw_inc),
    .stat_rx_rsfec_err_count        (stat_rx_rsfec_err_count),
    .stat_rx_rsfec_hi_ser           (stat_rx_rsfec_hi_ser),
    .counters_rx                    (counters_rx_r)
);

ethernet_flow_sync_bus #(.WIDTH(COUNTER_WORDS_TX*32)) counters_tx_sync (
    .src_clk    (tx_clk),
    .src_in     (counters_tx_t),
    .dest_clk   (ap_clk),
    .dest_out   (counters_tx)
);

ethernet_flow_sync_bus #(.WIDTH(COUNTER_WORDS_RX*32)) counters_rx_sync (
    .src_clk    (rx_clk),
    .src_in     (counters_rx_r),
    .dest_clk   (ap_clk),
    .dest_out   (counters_rx)
);

// The counter words start with the kernel clock bus, then the transmit and the receive bus, the later kernel clock counters follow them.
assign counters = {counters_kernel, counters_rx, counters_tx, counters_k};

// The lanes size the per lane counters, the counter words the whole block.
localparam [15:0] LAYOUT_COUNTER_WORDS = COUNTER_WORDS;
wire [31:0]     layout = {LAYOUT_COUNTER_WORDS, FEC_LANES, PCS_LANES};

ethernet_flow_configuration ethernet_flow_configuration_0 (
    .configuration      (configuration),
    .fifo_thresholds    (fifo_thresholds)
);

ethernet_flow_control_s_axi #(
    .COUNTER_WORDS      (COUNTER_WORDS),
    .FILTER_GROUPS      (FILTER_GROUPS),
    .OWN_ADDRESS_DEFAULT(`ETHERNET_FLOW_OWN_ADDRESS_@@@instance@@@)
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
  .fec_mode             (fec_mode),
  .max_frame            (max_frame),
  .filter_control       (filter_control),
  .filter_own_address   (filter_own_address),
  .filter_group_address (filter_group_address),
  .filter_group_valid   (filter_group_valid),
  .mac_info             (mac_info),
  .layout               (layout),
  .configuration        (configuration),
  .fifo_thresholds      (fifo_thresholds),
  .link_status          (link_status),
  .fifo_status          (fifo_status),
  .counters             (counters),
  .gt_rx_reset          (),
  .gt_reset_done        (8'b0),
  .drp_start            (drp_start),
  .drp_write            (drp_write),
  .drp_address          (drp_address),
  .drp_write_data       (drp_write_data),
  .drp_reset            (drp_reset_request),
  .drp_busy             (drp_busy),
  .drp_read_data        (drp_read_data)
);

endmodule
`default_nettype wire
