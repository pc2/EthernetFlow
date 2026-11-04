/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */

// DPI-C MAC stub replacing the CMAC IP for hw_emu.
// Uses named pipes to a software switch for inter-FPGA communication.
// Keeps the port names of the CMAC IP (relevant signals only), both MAC clocks are the kernel clock.
`include "ethernet_flow_define.v"

module ethernet_flow_cmac_stub #(
    parameter INSTANCE = 0
)(
    input  wire         ap_clk,
    output wire         gt_txusrclk2,
    output wire         gt_rxusrclk2,
    output wire [3:0]   gt_powergoodout,
    input  wire         sys_reset,
    output reg          usr_rx_reset,
    output reg          usr_tx_reset,
    // RX AXI-Stream (to the RX FIFO), the MAC has no ready input
    output reg          rx_axis_tvalid,
    output reg  [511:0] rx_axis_tdata,
    output reg          rx_axis_tlast,
    output reg  [63:0]  rx_axis_tkeep,
    // TX AXI-Stream (from the TX FIFO)
    output wire         tx_axis_tready,
    input  wire         tx_axis_tvalid,
    input  wire [511:0] tx_axis_tdata,
    input  wire         tx_axis_tlast,
    input  wire [63:0]  tx_axis_tkeep,
    // Control
    input  wire         ctl_rx_enable,
    input  wire         ctl_tx_enable,
    input  wire [8:0]   ctl_tx_pause_req,
    // Status
    output wire         stat_rx_aligned,
    output wire         stat_rx_aligned_err,
    output wire [19:0]  stat_rx_block_lock,
    output wire         stat_rx_got_signal_os,
    output wire         stat_rx_hi_ber,
    output wire         stat_rx_local_fault,
    output wire         stat_rx_misaligned,
    output wire         stat_rx_remote_fault,
    output wire         stat_rx_status,
    output wire [8:0]   stat_rx_pause_req,
    output wire         stat_tx_local_fault,
    // Statistics
    output wire [2:0]   stat_rx_bad_code,
    output wire [2:0]   stat_rx_bad_fcs,
    output wire [2:0]   stat_rx_fragment,
    output wire         stat_rx_jabber,
    output wire         stat_rx_oversize,
    output wire         stat_rx_packet_large,
    output wire [2:0]   stat_rx_packet_small,
    output wire         stat_rx_pause,
    output wire         stat_rx_user_pause,
    output wire [2:0]   stat_rx_stomped_fcs,
    output wire         stat_rx_toolong,
    output reg  [6:0]   stat_rx_total_bytes,
    output reg  [13:0]  stat_rx_total_good_bytes,
    output reg          stat_rx_total_good_packets,
    output reg  [2:0]   stat_rx_total_packets,
    output wire [2:0]   stat_rx_undersize,
    output wire         stat_tx_bad_fcs,
    output wire         stat_tx_frame_error,
    output reg  [5:0]   stat_tx_total_bytes,
    output reg  [13:0]  stat_tx_total_good_bytes,
    output reg          stat_tx_total_good_packets,
    output reg          stat_tx_total_packets,
    output reg          stat_tx_pause,
    output wire         stat_tx_user_pause
);

    import "DPI-C" function int  ethernet_flow_dpi_open(input int inst);
    import "DPI-C" function int  ethernet_flow_dpi_write(
        input int inst,
        input bit [511:0] data,
        input bit [63:0] keep,
        input int last
    );
    import "DPI-C" function int  ethernet_flow_dpi_read(
        input int inst,
        output bit [511:0] data,
        output bit [63:0] keep,
        output int last
    );
    import "DPI-C" function void ethernet_flow_dpi_close(input int inst);

    assign gt_txusrclk2 = ap_clk;
    assign gt_rxusrclk2 = ap_clk;
    assign gt_powergoodout = 4'hf;

    // The link is up once the switch has opened both pipes.
    reg connected = 1'b0;
    assign stat_rx_aligned = connected;
    assign stat_rx_status = connected;
    assign stat_rx_block_lock = {20{connected}};
    assign stat_rx_aligned_err = 1'b0;
    assign stat_rx_got_signal_os = 1'b0;
    assign stat_rx_hi_ber = 1'b0;
    assign stat_rx_local_fault = !connected;
    assign stat_rx_misaligned = 1'b0;
    assign stat_rx_remote_fault = 1'b0;
    assign stat_rx_pause_req = 9'b0;
    assign stat_tx_local_fault = 1'b0;

    assign stat_rx_bad_code = 3'b0;
    assign stat_rx_bad_fcs = 3'b0;
    assign stat_rx_fragment = 3'b0;
    assign stat_rx_jabber = 1'b0;
    assign stat_rx_oversize = 1'b0;
    assign stat_rx_packet_large = 1'b0;
    assign stat_rx_packet_small = 3'b0;
    assign stat_rx_pause = 1'b0;
    assign stat_rx_user_pause = 1'b0;
    assign stat_rx_stomped_fcs = 3'b0;
    assign stat_rx_toolong = 1'b0;
    assign stat_rx_undersize = 3'b0;
    assign stat_tx_bad_fcs = 1'b0;
    assign stat_tx_frame_error = 1'b0;
    assign stat_tx_user_pause = 1'b0;

    always @(posedge ap_clk) begin
        usr_rx_reset <= sys_reset;
        usr_tx_reset <= sys_reset;
    end

    function automatic [6:0] byte_count(input [63:0] keep);
        integer i;
        begin
            byte_count = 7'd0;
            for (i = 0; i < 64; i = i + 1) begin
                byte_count = byte_count + keep[i];
            end
        end
    endfunction

    // Pipe lifecycle, the pipes are closed while the MAC is in reset.
    int result;
    always @(posedge ap_clk) begin
        if (sys_reset) begin
            if (connected) ethernet_flow_dpi_close(INSTANCE);
            connected <= 1'b0;
        end else if (!connected) begin
            result = ethernet_flow_dpi_open(INSTANCE);
            if (result < 0) $fatal(1, "Ethernet pipe registration failed.");
            connected <= result == 1;
        end
    end

    final ethernet_flow_dpi_close(INSTANCE);

    // TX: accept a beat into a one entry buffer, then retry the nonblocking pipe write until it succeeds.
    bit [511:0] tx_data;
    bit [63:0] tx_keep;
    int tx_last;
    reg tx_pending = 1'b0;
    reg [8:0] pause_req_d = 9'b0;
    reg [6:0] tx_bytes;
    reg [6:0] tx_bytes_carry = 7'd0;

    assign tx_axis_tready = connected && ctl_tx_enable && !tx_pending;

    always @(posedge ap_clk) begin
        stat_tx_total_packets <= 1'b0;
        stat_tx_total_good_packets <= 1'b0;
        // The byte increment holds at most 63, a full beat spills into the next cycle, which never accepts a beat.
        stat_tx_total_bytes <= tx_bytes_carry[5:0];
        tx_bytes_carry <= 7'd0;
        stat_tx_total_good_bytes <= 14'b0;
        stat_tx_pause <= 1'b0;
        pause_req_d <= ctl_tx_pause_req;
        if (sys_reset || !connected) begin
            tx_pending <= 1'b0;
        end else begin
            // The MAC would send a pause frame on every rising request bit.
            if (|(ctl_tx_pause_req & ~pause_req_d)) stat_tx_pause <= 1'b1;
            if (tx_pending) begin
                result = ethernet_flow_dpi_write(INSTANCE, tx_data, tx_keep, tx_last);
                if (result < 0) $fatal(1, "Ethernet pipe write failed.");
                if (result == 1) tx_pending <= 1'b0;
            end else if (tx_axis_tvalid && tx_axis_tready) begin
                tx_data = tx_axis_tdata;
                tx_keep = tx_axis_tkeep;
                tx_last = int'(tx_axis_tlast);
                tx_bytes = byte_count(tx_axis_tkeep);
                tx_pending <= 1'b1;
                stat_tx_total_packets <= tx_axis_tlast;
                stat_tx_total_good_packets <= tx_axis_tlast;
                stat_tx_total_bytes <= tx_bytes > 7'd63 ? 6'd63 : tx_bytes[5:0];
                tx_bytes_carry <= tx_bytes > 7'd63 ? tx_bytes - 7'd63 : 7'd0;
                stat_tx_total_good_bytes <= tx_bytes;
            end
        end
    end

    // RX: present every record for one cycle, the MAC never waits for the receiver.
    bit [511:0] rx_data;
    bit [63:0] rx_keep;
    int rx_last;

    always @(posedge ap_clk) begin
        rx_axis_tvalid <= 1'b0;
        stat_rx_total_packets <= 3'b0;
        stat_rx_total_good_packets <= 1'b0;
        stat_rx_total_bytes <= 7'b0;
        stat_rx_total_good_bytes <= 14'b0;
        if (!sys_reset && connected && ctl_rx_enable) begin
            result = ethernet_flow_dpi_read(INSTANCE, rx_data, rx_keep, rx_last);
            if (result < 0) $fatal(1, "Ethernet pipe read failed.");
            if (result == 1) begin
                rx_axis_tvalid <= 1'b1;
                rx_axis_tdata <= rx_data;
                rx_axis_tkeep <= rx_keep;
                rx_axis_tlast <= rx_last != 0;
                stat_rx_total_packets <= {2'b0, rx_last != 0};
                stat_rx_total_good_packets <= rx_last != 0;
                stat_rx_total_bytes <= byte_count(rx_keep);
                stat_rx_total_good_bytes <= byte_count(rx_keep);
            end
        end
    end

endmodule
