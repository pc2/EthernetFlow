/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps
`include "ethernet_flow_define.v"

// The FIFOs between the kernel clock and the MAC clocks.
// The TX FIFO holds whole frames, so the MAC never waits inside a frame.
// The MAC receiver has no ready signal, so the RX FIFO accepts a frame only when a maximum frame fits,
// a frame that does not fit is dropped as a whole and counted.
// The receive address filter decides before the FIFO, a frame it rejects never occupies the FIFO and counts as filtered.
// The filter settings arrive in the MAC receive clock domain.
// Both streams carry the error mark at the last beat of a frame, it reaches the MAC on transmit and comes from the MAC and from cut frames on receive.
module ethernet_flow_io #(
    parameter integer DATA_WIDTH = 512,
    parameter integer RX_MAX_FRAME_BYTES = 9600,
    parameter integer RX_DEPTH = `ETHERNET_FLOW_RX_FIFO_DEPTH,
    parameter integer TX_DEPTH = `ETHERNET_FLOW_TX_FIFO_DEPTH,
    parameter integer RX_PROG_FULL = `ETHERNET_FLOW_RX_FIFO_PROG_FULL,
    parameter integer RX_PROG_EMPTY = `ETHERNET_FLOW_RX_FIFO_PROG_EMPTY,
    parameter integer FILTER_GROUPS = `ETHERNET_FLOW_RX_FILTER_GROUPS
)(
    input wire          ap_clk,
    input wire          ap_rst_n,

    input wire  [DATA_WIDTH-1:0] tx_axis_tdata,
    input wire  [DATA_WIDTH/8-1:0] tx_axis_tkeep,
    input wire          tx_axis_tlast,
    input wire          tx_axis_tuser,
    input wire          tx_axis_tvalid,
    output wire         tx_axis_tready,

    output wire [DATA_WIDTH-1:0] rx_axis_tdata,
    output wire [DATA_WIDTH/8-1:0] rx_axis_tkeep,
    output wire         rx_axis_tlast,
    output wire         rx_axis_tuser,
    output wire         rx_axis_tvalid,
    input wire          rx_axis_tready,

    input wire          tx_clk,
    output wire [DATA_WIDTH-1:0] mac_tx_tdata,
    output wire [DATA_WIDTH/8-1:0] mac_tx_tkeep,
    output wire         mac_tx_tlast,
    output wire         mac_tx_tuser,
    output wire         mac_tx_tvalid,
    input wire          mac_tx_tready,

    input wire          rx_clk,
    input wire          rx_rst_n,
    input wire  [DATA_WIDTH-1:0] mac_rx_tdata,
    input wire  [DATA_WIDTH/8-1:0] mac_rx_tkeep,
    input wire          mac_rx_tlast,
    input wire          mac_rx_tuser,
    input wire          mac_rx_tvalid,

    input wire          filter_enable,
    input wire          filter_broadcast,
    input wire          filter_all_groups,
    input wire  [47:0]  filter_own_address,
    input wire  [FILTER_GROUPS*48-1:0] filter_group_address,
    input wire  [FILTER_GROUPS-1:0]    filter_group_valid,

    output wire         fifo_tx_prog_full,
    output wire         fifo_tx_almost_full,
    output wire         fifo_tx_prog_empty_t,
    output wire         fifo_tx_almost_empty_t,
    output wire         fifo_rx_prog_full_r,
    output wire         fifo_rx_almost_full_r,
    output wire         fifo_rx_prog_empty,
    output wire         fifo_rx_almost_empty,

    // Fill of the TX FIFO in the kernel clock and of the RX FIFO in the MAC receive clock, in beats.
    output wire [31:0]  tx_fifo_count,
    output wire [31:0]  rx_fifo_count,

    output wire         rx_written,
    // A frame ends as dropped when none of its beats entered the FIFO and as cut when the closing beat ended it.
    output reg          rx_dropped,
    output reg          rx_cut,
    output reg          rx_filtered
);

localparam integer KEEP_WIDTH = DATA_WIDTH / 8;
// Three additional beats cover the FIFO count latency and the pending admission register.
localparam integer MAX_FRAME_BEATS = (RX_MAX_FRAME_BYTES + KEEP_WIDTH - 1) / KEEP_WIDTH + 3;
localparam integer RX_COUNT_WIDTH = $clog2(RX_DEPTH) + 1;
localparam integer TX_COUNT_WIDTH = $clog2(TX_DEPTH) + 1;

wire [TX_COUNT_WIDTH-1:0] tx_count;
assign tx_fifo_count = {{(32 - TX_COUNT_WIDTH){1'b0}}, tx_count};

xpm_fifo_axis #(
    .CDC_SYNC_STAGES    (3),
    .CLOCKING_MODE      ("independent_clock"),
    .FIFO_DEPTH         (TX_DEPTH),
    .FIFO_MEMORY_TYPE   ("auto"),
    .PACKET_FIFO        ("true"),
    .PROG_EMPTY_THRESH  (TX_DEPTH / 4),
    .PROG_FULL_THRESH   (TX_DEPTH / 4 * 3),
    .RELATED_CLOCKS     (0),
    .TDATA_WIDTH        (DATA_WIDTH),
    .TUSER_WIDTH        (1),
    // Bit 13 delays the packet count crossing by three cycles so short frames remain contiguous at the MAC.
    .USE_ADV_FEATURES   ("3A0E"),
    .WR_DATA_COUNT_WIDTH (TX_COUNT_WIDTH)
) tx_fifo (
    .s_aresetn          (ap_rst_n),
    .s_aclk             (ap_clk),
    .m_aclk             (tx_clk),
    .s_axis_tvalid      (tx_axis_tvalid),
    .s_axis_tready      (tx_axis_tready),
    .s_axis_tdata       (tx_axis_tdata),
    .s_axis_tstrb       ({KEEP_WIDTH{1'b1}}),
    .s_axis_tkeep       (tx_axis_tkeep),
    .s_axis_tlast       (tx_axis_tlast),
    .s_axis_tid         (1'b0),
    .s_axis_tdest       (1'b0),
    .s_axis_tuser       (tx_axis_tuser),
    .m_axis_tvalid      (mac_tx_tvalid),
    .m_axis_tready      (mac_tx_tready),
    .m_axis_tdata       (mac_tx_tdata),
    .m_axis_tstrb       (),
    .m_axis_tkeep       (mac_tx_tkeep),
    .m_axis_tlast       (mac_tx_tlast),
    .m_axis_tid         (),
    .m_axis_tdest       (),
    .m_axis_tuser       (mac_tx_tuser),
    .prog_full_axis     (fifo_tx_prog_full),
    .wr_data_count_axis (tx_count),
    .almost_full_axis   (fifo_tx_almost_full),
    .prog_empty_axis    (fifo_tx_prog_empty_t),
    .rd_data_count_axis (),
    .almost_empty_axis  (fifo_tx_almost_empty_t),
    .injectsbiterr_axis (1'b0),
    .injectdbiterr_axis (1'b0),
    .sbiterr_axis       (),
    .dbiterr_axis       ()
);

wire [RX_COUNT_WIDTH-1:0] rx_count;
wire                      rx_fifo_tready;
wire [DATA_WIDTH-1:0]      guard_tdata;
wire [KEEP_WIDTH-1:0]      guard_tkeep;
wire                      guard_tlast;
wire                      guard_tuser;
wire                      guard_tvalid;
wire                      guard_accept;
reg                       in_frame;
reg                       lost;
reg                       filtered;
reg                       written_any;
reg                       terminate;
reg                       rx_fifo_tvalid;
reg                       rx_fifo_tlast;
reg                       rx_fifo_tuser;
reg                       rx_fifo_terminate;
reg [KEEP_WIDTH-1:0]      rx_fifo_tkeep;
reg [DATA_WIDTH-1:0]      rx_fifo_tdata;

ethernet_flow_filter #(
    .GROUPS         (FILTER_GROUPS),
    .DATA_WIDTH     (DATA_WIDTH)
) ethernet_flow_filter_0 (
    .clk            (rx_clk),
    .enable         (filter_enable),
    .broadcast      (filter_broadcast),
    .all_groups     (filter_all_groups),
    .own_address    (filter_own_address),
    .group_address  (filter_group_address),
    .group_valid    (filter_group_valid),
    .s_tdata        (mac_rx_tdata),
    .s_tkeep        (mac_rx_tkeep),
    .s_tlast        (mac_rx_tlast),
    .s_tuser        (mac_rx_tuser && mac_rx_tlast),
    .s_tvalid       (mac_rx_tvalid),
    .m_tdata        (guard_tdata),
    .m_tkeep        (guard_tkeep),
    .m_tlast        (guard_tlast),
    .m_tuser        (guard_tuser),
    .m_tvalid       (guard_tvalid),
    .m_accept       (guard_accept)
);

// The decision for a frame falls at its first beat and holds until its last beat.
wire room = rx_count <= RX_DEPTH - MAX_FRAME_BEATS;
wire first = !in_frame;
wire frame_ok = first ? (!terminate && room && guard_accept) : !lost;
wire write = guard_tvalid && frame_ok && !terminate;
wire admission_ready = !rx_fifo_tvalid || rx_fifo_tready;
wire admitted = write && admission_ready;
wire beat_lost = guard_tvalid && !admitted;
wire frame_lost = first ? beat_lost : (lost || beat_lost);
wire frame_filtered = first ? !guard_accept : filtered;

// The admission register holds its beat while the FIFO stalls and gives closing error beats priority.
always @(posedge rx_clk) begin
    if (!rx_rst_n) rx_fifo_tvalid <= 1'b0;
    else if (admission_ready) rx_fifo_tvalid <= write || terminate;
    if (admission_ready) begin
        rx_fifo_tlast <= terminate || guard_tlast;
        rx_fifo_tuser <= terminate || (guard_tuser && guard_tlast);
        rx_fifo_terminate <= terminate;
        rx_fifo_tkeep <= terminate ? {{(KEEP_WIDTH-1){1'b0}}, 1'b1} : guard_tkeep;
        rx_fifo_tdata <= terminate ? {DATA_WIDTH{1'b0}} : guard_tdata;
    end
end

assign rx_written = rx_fifo_tvalid && rx_fifo_tready && !rx_fifo_terminate;
assign rx_fifo_count = {{(32 - RX_COUNT_WIDTH){1'b0}}, rx_count};

// A lost frame got the closing beat when an earlier beat of it entered the FIFO.
wire frame_cut = !first && written_any;

always @(posedge rx_clk) begin
    if (!rx_rst_n) begin
        in_frame <= 1'b0;
        lost <= 1'b0;
        filtered <= 1'b0;
        written_any <= 1'b0;
        terminate <= 1'b0;
        rx_dropped <= 1'b0;
        rx_cut <= 1'b0;
        rx_filtered <= 1'b0;
    end else begin
        rx_dropped <= 1'b0;
        rx_cut <= 1'b0;
        rx_filtered <= 1'b0;
        if (terminate && admission_ready) begin
            terminate <= 1'b0;
        end
        if (guard_tvalid) begin
            in_frame <= !guard_tlast;
            lost <= frame_lost;
            filtered <= frame_filtered;
            written_any <= first ? admitted : (written_any || admitted);
            if (beat_lost && !first && !lost && written_any) begin
                terminate <= 1'b1;
            end
            if (guard_tlast && frame_filtered) begin
                rx_filtered <= 1'b1;
            end else if (guard_tlast && frame_lost && frame_cut) begin
                rx_cut <= 1'b1;
            end else if (guard_tlast && frame_lost) begin
                rx_dropped <= 1'b1;
            end
        end
    end
end

xpm_fifo_axis #(
    .CDC_SYNC_STAGES     (3),
    .CLOCKING_MODE       ("independent_clock"),
    .FIFO_DEPTH          (RX_DEPTH),
    .FIFO_MEMORY_TYPE    ("auto"),
    .PACKET_FIFO         ("false"),
    .PROG_EMPTY_THRESH   (RX_PROG_EMPTY),
    .PROG_FULL_THRESH    (RX_PROG_FULL),
    .RD_DATA_COUNT_WIDTH (RX_COUNT_WIDTH),
    .RELATED_CLOCKS      (0),
    .TDATA_WIDTH         (DATA_WIDTH),
    .TUSER_WIDTH         (1),
    .USE_ADV_FEATURES    ("1E0E"),
    .WR_DATA_COUNT_WIDTH (RX_COUNT_WIDTH)
) rx_fifo (
    .s_aresetn          (rx_rst_n),
    .s_aclk             (rx_clk),
    .m_aclk             (ap_clk),
    .s_axis_tvalid      (rx_fifo_tvalid),
    .s_axis_tready      (rx_fifo_tready),
    .s_axis_tdata       (rx_fifo_tdata),
    .s_axis_tstrb       ({KEEP_WIDTH{1'b1}}),
    .s_axis_tkeep       (rx_fifo_tkeep),
    .s_axis_tlast       (rx_fifo_tlast),
    .s_axis_tid         (1'b0),
    .s_axis_tdest       (1'b0),
    .s_axis_tuser       (rx_fifo_tuser),
    .m_axis_tvalid      (rx_axis_tvalid),
    .m_axis_tready      (rx_axis_tready),
    .m_axis_tdata       (rx_axis_tdata),
    .m_axis_tstrb       (),
    .m_axis_tkeep       (rx_axis_tkeep),
    .m_axis_tlast       (rx_axis_tlast),
    .m_axis_tid         (),
    .m_axis_tdest       (),
    .m_axis_tuser       (rx_axis_tuser),
    .prog_full_axis     (fifo_rx_prog_full_r),
    .wr_data_count_axis (rx_count),
    .almost_full_axis   (fifo_rx_almost_full_r),
    .prog_empty_axis    (fifo_rx_prog_empty),
    .rd_data_count_axis (),
    .almost_empty_axis  (fifo_rx_almost_empty),
    .injectsbiterr_axis (1'b0),
    .injectdbiterr_axis (1'b0),
    .sbiterr_axis       (),
    .dbiterr_axis       ()
);

endmodule
`default_nettype wire
