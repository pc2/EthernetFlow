/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps

// Accumulates the frame counters of the kernel, the MAC statistics and the link events.
// Every counter lives in the clock domain of its source, the template carries the transmit and receive buses into the kernel clock as snapshots.
// The MAC statistics are registered once before they are added, because the outputs of the MAC hard block leave too little of the cycle for the adders.
// A link event is a change of a status into its bad state, the state at the counter reset is the starting point.
// Every bus starts with its 64 bit counters as low and high word, followed by its 32 bit words.
// Word order of counters_k, transmitted frames, received frames, cycles a transmit beat waited, then the maximum TX FIFO fill.
// Word order of counters_tx, packets, good packets, bytes, good bytes, frames handed to the MAC, unicast, multicast, broadcast, VLAN packets and paused cycles,
// then pause frames, priority pause frames, pause frames of classes 0 to 8, bad FCS, frame errors, small and large packets,
// underflows, overflows, local fault events, pauses of the transmitter and pause requests.
// Word order of counters_rx, packets, good packets, bytes, good bytes, unicast, multicast, broadcast, VLAN packets, dropped and filtered frames,
// RS-FEC codewords, corrected codewords and symbol errors of lanes 0 to 3,
// then bad FCS, stomped FCS, packets with bad FCS, undersize, fragment, oversize, too long, jabber, small, large, truncated,
// bad code, bad preamble, bad SFD, length in range errors, cut frames, pause frames, priority pause frames,
// pause frames with a time and with zero time for classes 0 to 8, the link events, uncorrected codewords,
// BIP-8 errors and sync header errors of PCS lanes 0 to 19,
// then the maximum RX FIFO fill, the pause in flight maximum, the last received pause time of classes 0 to 8 with two classes per word,
// and the PCS lane number of every received lane with six lanes per word.
// Word order of counters_kernel, frames the length guard cut at the transmit limit, received frames delivered with the error mark,
// then transmitted frames whose source is not the own address.
// The link events in order are aligned lost, status lost, block lock lost, sync error, alignment error, misalignment, high bit error rate,
// local fault, remote fault, received local fault, internal local fault, lane marker error, lane marker length error,
// lane marker repeat error and RS-FEC high symbol error rate.
module ethernet_flow_monitor(
    input wire        clk,
    input wire        rst,
    input wire        counter_reset,
    input wire        tx_tvalid,
    input wire        tx_tready,
    input wire        tx_tlast,
    input wire        rx_tvalid,
    input wire        rx_tready,
    input wire        rx_tlast,
    input wire        rx_tuser,
    input wire        tx_oversize,
    input wire        tx_foreign_source,
    input wire [31:0] tx_fifo_count,
    output wire [7*32-1:0] counters_k,
    output wire [3*32-1:0] counters_kernel,

    input wire        tx_clk,
    input wire        tx_rst,
    input wire        counter_reset_t,
    input wire        mac_tx_tvalid,
    input wire        mac_tx_tready,
    input wire        mac_tx_tlast,
    input wire        tx_ovfout,
    input wire        tx_unfout,
    input wire        stat_tx_total_packets,
    input wire        stat_tx_total_good_packets,
    input wire [5:0]  stat_tx_total_bytes,
    input wire [13:0] stat_tx_total_good_bytes,
    input wire        stat_tx_unicast,
    input wire        stat_tx_multicast,
    input wire        stat_tx_broadcast,
    input wire        stat_tx_vlan,
    input wire        stat_tx_pause,
    input wire        stat_tx_user_pause,
    input wire [8:0]  stat_tx_pause_valid,
    input wire        stat_tx_bad_fcs,
    input wire        stat_tx_frame_error,
    input wire        stat_tx_packet_small,
    input wire        stat_tx_packet_large,
    input wire        stat_tx_local_fault,
    input wire [31:0] tx_paused_count,
    input wire [63:0] tx_paused_cycles,
    input wire [31:0] pause_request_count,
    output wire [40*32-1:0] counters_tx,

    input wire        rx_clk,
    input wire        rx_rst,
    input wire        counter_reset_r,
    input wire        rx_dropped,
    input wire        rx_cut,
    input wire        rx_filtered,
    input wire        rx_written,
    input wire        fifo_rx_prog_full,
    input wire [31:0] rx_fifo_count,
    input wire [2:0]  stat_rx_total_packets,
    input wire        stat_rx_total_good_packets,
    input wire [6:0]  stat_rx_total_bytes,
    input wire [13:0] stat_rx_total_good_bytes,
    input wire        stat_rx_unicast,
    input wire        stat_rx_multicast,
    input wire        stat_rx_broadcast,
    input wire        stat_rx_vlan,
    input wire [2:0]  stat_rx_bad_fcs,
    input wire [2:0]  stat_rx_stomped_fcs,
    input wire        stat_rx_packet_bad_fcs,
    input wire [2:0]  stat_rx_undersize,
    input wire [2:0]  stat_rx_fragment,
    input wire        stat_rx_oversize,
    input wire        stat_rx_toolong,
    input wire        stat_rx_jabber,
    input wire [2:0]  stat_rx_packet_small,
    input wire        stat_rx_packet_large,
    input wire        stat_rx_truncated,
    input wire [2:0]  stat_rx_bad_code,
    input wire        stat_rx_bad_preamble,
    input wire        stat_rx_bad_sfd,
    input wire        stat_rx_inrangeerr,
    input wire        stat_rx_pause,
    input wire        stat_rx_user_pause,
    input wire [8:0]  stat_rx_pause_valid,
    input wire [9*16-1:0] stat_rx_pause_quanta,
    input wire        stat_rx_aligned,
    input wire        stat_rx_status,
    input wire [19:0] stat_rx_block_lock,
    input wire [19:0] stat_rx_synced_err,
    input wire        stat_rx_aligned_err,
    input wire        stat_rx_misaligned,
    input wire        stat_rx_hi_ber,
    input wire        stat_rx_local_fault,
    input wire        stat_rx_remote_fault,
    input wire        stat_rx_received_local_fault,
    input wire        stat_rx_internal_local_fault,
    input wire [19:0] stat_rx_mf_err,
    input wire [19:0] stat_rx_mf_len_err,
    input wire [19:0] stat_rx_mf_repeat_err,
    input wire [19:0] stat_rx_bip_err,
    input wire [39:0] stat_rx_framing_err,
    input wire [19:0] stat_rx_framing_err_valid,
    input wire [99:0] stat_rx_pcsl_number,
    input wire        stat_rx_rsfec_cw_inc,
    input wire        stat_rx_rsfec_corrected_cw_inc,
    input wire        stat_rx_rsfec_uncorrected_cw_inc,
    input wire [11:0] stat_rx_rsfec_err_count,
    input wire        stat_rx_rsfec_hi_ser,
    output wire [135*32-1:0] counters_rx
);

genvar i;

// Kernel clock.

reg [63:0] tx_frames;
reg [63:0] rx_frames;
reg [63:0] tx_stall_cycles;
reg [31:0] tx_fifo_fill;
reg [31:0] tx_fifo_max;
reg [31:0] tx_oversize_frames;
reg [31:0] rx_marked_frames;
reg [31:0] tx_foreign_source_frames;

always @(posedge clk) begin
    tx_fifo_fill <= tx_fifo_count;
    if (rst || counter_reset) begin
        tx_frames <= 64'b0;
        rx_frames <= 64'b0;
        tx_stall_cycles <= 64'b0;
        tx_fifo_max <= 32'b0;
        tx_oversize_frames <= 32'b0;
        rx_marked_frames <= 32'b0;
        tx_foreign_source_frames <= 32'b0;
    end else begin
        if (tx_oversize) begin
            tx_oversize_frames <= tx_oversize_frames + 1'b1;
        end
        if (tx_foreign_source) begin
            tx_foreign_source_frames <= tx_foreign_source_frames + 1'b1;
        end
        if (rx_tvalid && rx_tready && rx_tlast && rx_tuser) begin
            rx_marked_frames <= rx_marked_frames + 1'b1;
        end
        if (tx_tvalid && tx_tready && tx_tlast) begin
            tx_frames <= tx_frames + 1'b1;
        end
        if (rx_tvalid && rx_tready && rx_tlast) begin
            rx_frames <= rx_frames + 1'b1;
        end
        if (tx_tvalid && !tx_tready) begin
            tx_stall_cycles <= tx_stall_cycles + 1'b1;
        end
        if (tx_fifo_fill > tx_fifo_max) begin
            tx_fifo_max <= tx_fifo_fill;
        end
    end
end

assign counters_k = {tx_fifo_max, tx_stall_cycles, rx_frames, tx_frames};
assign counters_kernel = {tx_foreign_source_frames, rx_marked_frames, tx_oversize_frames};

// MAC transmit clock.

localparam integer TX64 = 9;
localparam integer TX32 = 18;

reg        mac_tx_tvalid_q;
reg        mac_tx_tready_q;
reg        mac_tx_tlast_q;
reg        tx_total_packets_q;
reg        tx_total_good_packets_q;
reg [5:0]  tx_total_bytes_q;
reg [13:0] tx_total_good_bytes_q;
reg        tx_unicast_q;
reg        tx_multicast_q;
reg        tx_broadcast_q;
reg        tx_vlan_q;
reg        tx_pause_q;
reg        tx_user_pause_q;
reg [8:0]  tx_pause_valid_q;
reg        tx_bad_fcs_q;
reg        tx_frame_error_q;
reg        tx_packet_small_q;
reg        tx_packet_large_q;
reg [2:0]  tx_bad_q;
reg [2:0]  tx_bad_d;

always @(posedge tx_clk) begin
    mac_tx_tvalid_q <= mac_tx_tvalid;
    mac_tx_tready_q <= mac_tx_tready;
    mac_tx_tlast_q <= mac_tx_tlast;
    tx_total_packets_q <= stat_tx_total_packets;
    tx_total_good_packets_q <= stat_tx_total_good_packets;
    tx_total_bytes_q <= stat_tx_total_bytes;
    tx_total_good_bytes_q <= stat_tx_total_good_bytes;
    tx_unicast_q <= stat_tx_unicast;
    tx_multicast_q <= stat_tx_multicast;
    tx_broadcast_q <= stat_tx_broadcast;
    tx_vlan_q <= stat_tx_vlan;
    tx_pause_q <= stat_tx_pause;
    tx_user_pause_q <= stat_tx_user_pause;
    tx_pause_valid_q <= stat_tx_pause_valid;
    tx_bad_fcs_q <= stat_tx_bad_fcs;
    tx_frame_error_q <= stat_tx_frame_error;
    tx_packet_small_q <= stat_tx_packet_small;
    tx_packet_large_q <= stat_tx_packet_large;
    tx_bad_q <= {stat_tx_local_fault, tx_ovfout, tx_unfout};
    tx_bad_d <= tx_bad_q;
end

wire [2:0] tx_events = tx_bad_q & ~tx_bad_d;

wire [TX64*14-1:0] tx64_inc = {
    13'b0, tx_vlan_q,
    13'b0, tx_broadcast_q,
    13'b0, tx_multicast_q,
    13'b0, tx_unicast_q,
    13'b0, mac_tx_tvalid_q && mac_tx_tready_q && mac_tx_tlast_q,
    tx_total_good_bytes_q,
    8'b0, tx_total_bytes_q,
    13'b0, tx_total_good_packets_q,
    13'b0, tx_total_packets_q
};

wire [TX32-1:0] tx32_inc = {
    tx_events,
    tx_packet_large_q,
    tx_packet_small_q,
    tx_frame_error_q,
    tx_bad_fcs_q,
    tx_pause_valid_q,
    tx_user_pause_q,
    tx_pause_q
};

generate
    for (i = 0; i < TX64; i = i + 1) begin : tx64_counter
        reg [63:0] value;
        always @(posedge tx_clk) begin
            if (tx_rst || counter_reset_t) begin
                value <= 64'b0;
            end else begin
                value <= value + tx64_inc[i*14 +: 14];
            end
        end
        assign counters_tx[i*64 +: 64] = value;
    end
    for (i = 0; i < TX32; i = i + 1) begin : tx32_counter
        reg [31:0] value;
        always @(posedge tx_clk) begin
            if (tx_rst || counter_reset_t) begin
                value <= 32'b0;
            end else begin
                value <= value + tx32_inc[i];
            end
        end
        assign counters_tx[(2*TX64 + 2 + i)*32 +: 32] = value;
    end
endgenerate

assign counters_tx[2*TX64*32 +: 64] = tx_paused_cycles;
assign counters_tx[(2*TX64 + 2 + TX32)*32 +: 64] = {pause_request_count, tx_paused_count};

// MAC receive clock.

localparam integer RX64 = 16;
localparam integer RX32 = 92;
localparam integer RX_EVENTS = 15;

reg [2:0]  rx_total_packets_q;
reg        rx_total_good_packets_q;
reg [6:0]  rx_total_bytes_q;
reg [13:0] rx_total_good_bytes_q;
reg        rx_unicast_q;
reg        rx_multicast_q;
reg        rx_broadcast_q;
reg        rx_vlan_q;
reg [2:0]  rx_bad_fcs_q;
reg [2:0]  rx_stomped_fcs_q;
reg        rx_packet_bad_fcs_q;
reg [2:0]  rx_undersize_q;
reg [2:0]  rx_fragment_q;
reg        rx_oversize_q;
reg        rx_toolong_q;
reg        rx_jabber_q;
reg [2:0]  rx_packet_small_q;
reg        rx_packet_large_q;
reg        rx_truncated_q;
reg [2:0]  rx_bad_code_q;
reg        rx_bad_preamble_q;
reg        rx_bad_sfd_q;
reg        rx_inrangeerr_q;
reg        rx_pause_q;
reg        rx_user_pause_q;
reg [8:0]  rx_pause_valid_q;
reg [9*16-1:0] rx_pause_quanta_q;
reg [19:0] rx_bip_err_q;
reg [39:0] rx_framing_err_q;
reg [19:0] rx_framing_err_valid_q;
reg [99:0] rx_pcsl_number_q;
reg        rx_rsfec_cw_inc_q;
reg        rx_rsfec_corrected_cw_inc_q;
reg        rx_rsfec_uncorrected_cw_inc_q;
reg [11:0] rx_rsfec_err_count_q;
reg [31:0] rx_fifo_fill;
reg [RX_EVENTS-1:0] rx_bad_q;
reg [RX_EVENTS-1:0] rx_bad_d;

always @(posedge rx_clk) begin
    rx_total_packets_q <= stat_rx_total_packets;
    rx_total_good_packets_q <= stat_rx_total_good_packets;
    rx_total_bytes_q <= stat_rx_total_bytes;
    rx_total_good_bytes_q <= stat_rx_total_good_bytes;
    rx_unicast_q <= stat_rx_unicast;
    rx_multicast_q <= stat_rx_multicast;
    rx_broadcast_q <= stat_rx_broadcast;
    rx_vlan_q <= stat_rx_vlan;
    rx_bad_fcs_q <= stat_rx_bad_fcs;
    rx_stomped_fcs_q <= stat_rx_stomped_fcs;
    rx_packet_bad_fcs_q <= stat_rx_packet_bad_fcs;
    rx_undersize_q <= stat_rx_undersize;
    rx_fragment_q <= stat_rx_fragment;
    rx_oversize_q <= stat_rx_oversize;
    rx_toolong_q <= stat_rx_toolong;
    rx_jabber_q <= stat_rx_jabber;
    rx_packet_small_q <= stat_rx_packet_small;
    rx_packet_large_q <= stat_rx_packet_large;
    rx_truncated_q <= stat_rx_truncated;
    rx_bad_code_q <= stat_rx_bad_code;
    rx_bad_preamble_q <= stat_rx_bad_preamble;
    rx_bad_sfd_q <= stat_rx_bad_sfd;
    rx_inrangeerr_q <= stat_rx_inrangeerr;
    rx_pause_q <= stat_rx_pause;
    rx_user_pause_q <= stat_rx_user_pause;
    rx_pause_valid_q <= stat_rx_pause_valid;
    rx_pause_quanta_q <= stat_rx_pause_quanta;
    rx_bip_err_q <= stat_rx_bip_err;
    rx_framing_err_q <= stat_rx_framing_err;
    rx_framing_err_valid_q <= stat_rx_framing_err_valid;
    rx_pcsl_number_q <= stat_rx_pcsl_number;
    rx_rsfec_cw_inc_q <= stat_rx_rsfec_cw_inc;
    rx_rsfec_corrected_cw_inc_q <= stat_rx_rsfec_corrected_cw_inc;
    rx_rsfec_uncorrected_cw_inc_q <= stat_rx_rsfec_uncorrected_cw_inc;
    rx_rsfec_err_count_q <= stat_rx_rsfec_err_count;
    rx_fifo_fill <= rx_fifo_count;
    rx_bad_q <= {
        stat_rx_rsfec_hi_ser,
        |stat_rx_mf_repeat_err,
        |stat_rx_mf_len_err,
        |stat_rx_mf_err,
        stat_rx_internal_local_fault,
        stat_rx_received_local_fault,
        stat_rx_remote_fault,
        stat_rx_local_fault,
        stat_rx_hi_ber,
        stat_rx_misaligned,
        stat_rx_aligned_err,
        |stat_rx_synced_err,
        !(&stat_rx_block_lock),
        !stat_rx_status,
        !stat_rx_aligned
    };
    rx_bad_d <= rx_bad_q;
end

wire [RX_EVENTS-1:0] rx_events = rx_bad_q & ~rx_bad_d;

wire [RX64*14-1:0] rx64_inc = {
    11'b0, rx_rsfec_err_count_q[9 +: 3],
    11'b0, rx_rsfec_err_count_q[6 +: 3],
    11'b0, rx_rsfec_err_count_q[3 +: 3],
    11'b0, rx_rsfec_err_count_q[0 +: 3],
    13'b0, rx_rsfec_corrected_cw_inc_q,
    13'b0, rx_rsfec_cw_inc_q,
    13'b0, rx_filtered,
    13'b0, rx_dropped,
    13'b0, rx_vlan_q,
    13'b0, rx_broadcast_q,
    13'b0, rx_multicast_q,
    13'b0, rx_unicast_q,
    rx_total_good_bytes_q,
    7'b0, rx_total_bytes_q,
    13'b0, rx_total_good_packets_q,
    11'b0, rx_total_packets_q
};

// Pause frames per class, with a pause time and with zero time that releases the pause.
wire [8:0] rx_pause_xoff;
wire [8:0] rx_pause_xon;
wire [20*3-1:0] rx_framing_inc;

generate
    for (i = 0; i < 9; i = i + 1) begin : pause_class
        assign rx_pause_xoff[i] = rx_pause_valid_q[i] && rx_pause_quanta_q[i*16 +: 16] != 16'b0;
        assign rx_pause_xon[i] = rx_pause_valid_q[i] && rx_pause_quanta_q[i*16 +: 16] == 16'b0;
    end
    for (i = 0; i < 20; i = i + 1) begin : framing_lane
        assign rx_framing_inc[i*3 +: 3] = rx_framing_err_valid_q[i] ? {1'b0, rx_framing_err_q[i*2 +: 2]} : 3'b0;
    end
endgenerate

function automatic [59:0] widen(input [19:0] bits);
    integer lane;
    begin
        for (lane = 0; lane < 20; lane = lane + 1) begin
            widen[lane*3 +: 3] = {2'b0, bits[lane]};
        end
    end
endfunction

function automatic [26:0] widen9(input [8:0] bits);
    integer bit_index;
    begin
        for (bit_index = 0; bit_index < 9; bit_index = bit_index + 1) begin
            widen9[bit_index*3 +: 3] = {2'b0, bits[bit_index]};
        end
    end
endfunction

function automatic [RX_EVENTS*3-1:0] widen_events(input [RX_EVENTS-1:0] bits);
    integer bit_index;
    begin
        for (bit_index = 0; bit_index < RX_EVENTS; bit_index = bit_index + 1) begin
            widen_events[bit_index*3 +: 3] = {2'b0, bits[bit_index]};
        end
    end
endfunction

wire [RX32*3-1:0] rx32_inc = {
    rx_framing_inc,
    widen(rx_bip_err_q),
    2'b0, rx_rsfec_uncorrected_cw_inc_q,
    widen_events(rx_events),
    widen9(rx_pause_xon),
    widen9(rx_pause_xoff),
    2'b0, rx_user_pause_q,
    2'b0, rx_pause_q,
    2'b0, rx_cut,
    2'b0, rx_inrangeerr_q,
    2'b0, rx_bad_sfd_q,
    2'b0, rx_bad_preamble_q,
    rx_bad_code_q,
    2'b0, rx_truncated_q,
    2'b0, rx_packet_large_q,
    rx_packet_small_q,
    2'b0, rx_jabber_q,
    2'b0, rx_toolong_q,
    2'b0, rx_oversize_q,
    rx_fragment_q,
    rx_undersize_q,
    2'b0, rx_packet_bad_fcs_q,
    rx_stomped_fcs_q,
    rx_bad_fcs_q
};

generate
    for (i = 0; i < RX64; i = i + 1) begin : rx64_counter
        reg [63:0] value;
        always @(posedge rx_clk) begin
            if (rx_rst || counter_reset_r) begin
                value <= 64'b0;
            end else begin
                value <= value + rx64_inc[i*14 +: 14];
            end
        end
        assign counters_rx[i*64 +: 64] = value;
    end
    for (i = 0; i < RX32; i = i + 1) begin : rx32_counter
        reg [31:0] value;
        always @(posedge rx_clk) begin
            if (rx_rst || counter_reset_r) begin
                value <= 32'b0;
            end else begin
                value <= value + rx32_inc[i*3 +: 3];
            end
        end
        assign counters_rx[(2*RX64 + i)*32 +: 32] = value;
    end
endgenerate

// The beats that arrive while the FIFO is above its request threshold show the headroom a pause needs.
reg [31:0] pause_inflight;
reg [31:0] pause_inflight_max;
reg [31:0] rx_fifo_max;
reg [9*16-1:0] rx_pause_quanta_last;
integer pause_class_index;

always @(posedge rx_clk) begin
    if (rx_rst || counter_reset_r) begin
        pause_inflight <= 32'b0;
        pause_inflight_max <= 32'b0;
        rx_fifo_max <= 32'b0;
        rx_pause_quanta_last <= {9*16{1'b0}};
    end else begin
        if (!fifo_rx_prog_full) begin
            pause_inflight <= 32'b0;
            if (pause_inflight > pause_inflight_max) begin
                pause_inflight_max <= pause_inflight;
            end
        end else if (rx_written) begin
            pause_inflight <= pause_inflight + 1'b1;
        end
        if (rx_fifo_fill > rx_fifo_max) begin
            rx_fifo_max <= rx_fifo_fill;
        end
        for (pause_class_index = 0; pause_class_index < 9; pause_class_index = pause_class_index + 1) begin
            if (rx_pause_valid_q[pause_class_index]) begin
                rx_pause_quanta_last[pause_class_index*16 +: 16] <= rx_pause_quanta_q[pause_class_index*16 +: 16];
            end
        end
    end
end

localparam integer RX_VALUES = 2*RX64 + RX32;

assign counters_rx[RX_VALUES*32 +: 32] = rx_fifo_max;
assign counters_rx[(RX_VALUES + 1)*32 +: 32] = pause_inflight_max;
assign counters_rx[(RX_VALUES + 2)*32 +: 5*32] = {16'b0, rx_pause_quanta_last};
assign counters_rx[(RX_VALUES + 7)*32 +: 4*32] = {
    22'b0, rx_pcsl_number_q[90 +: 10],
    2'b0, rx_pcsl_number_q[60 +: 30],
    2'b0, rx_pcsl_number_q[30 +: 30],
    2'b0, rx_pcsl_number_q[0 +: 30]
};

endmodule
`default_nettype wire
