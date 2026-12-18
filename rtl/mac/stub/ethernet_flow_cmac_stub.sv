/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */

// DPI-C MAC stub replacing the CMAC IP for hw_emu.
// Uses named pipes to a software switch for inter-FPGA communication.
// Keeps the port names of the CMAC IP (relevant signals only), both MAC clocks are the kernel clock.
// Pause frames travel through the pipes like on the link, global pause with opcode 0x0001 and priority pause with 0x0101.
// Like the CMAC the statistics count global pause frames in stat_*_pause and priority pause frames in stat_*_user_pause.
// The received pause classes and times come out on one bus with 16 bits per class instead of the nine ports of the CMAC.
// The DRP answers from an attribute memory that holds the pause frame fields at the addresses of the CMAC,
// the pause frames carry its source addresses, and the DRP reset leaves the emulated link up.
// Like the CMAC the stub pauses on received global and priority pause frames only with their pause packet checks enabled.
// Every MAC control frame stays out of the receive stream.
// A frame marked at its last beat travels with the error flag of the pipe record, counts as a transmit frame error like on the CMAC and arrives marked.
// A quanta lasts one cycle, the time the stub takes for one 64 byte beat, and one quanta and refresh time serve every class.
`include "ethernet_flow_define.v"

module ethernet_flow_cmac_stub #(
    parameter INSTANCE = 0,
    parameter [47:0] OWN_ADDRESS = 48'h0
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
    output reg          rx_axis_tuser,
    // TX AXI-Stream (from the TX FIFO)
    output wire         tx_axis_tready,
    input  wire         tx_axis_tvalid,
    input  wire [511:0] tx_axis_tdata,
    input  wire         tx_axis_tlast,
    input  wire [63:0]  tx_axis_tkeep,
    input  wire         tx_axis_tuser,
    // Control
    input  wire         ctl_rx_enable,
    input  wire         ctl_rx_enable_gpp,
    input  wire         ctl_rx_enable_ppp,
    input  wire         ctl_tx_enable,
    input  wire [8:0]   ctl_tx_pause_enable,
    input  wire [8:0]   ctl_tx_pause_req,
    input  wire [15:0]  ctl_tx_pause_quanta,
    input  wire [15:0]  ctl_tx_pause_refresh_timer,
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
    output reg  [2:0]   stat_rx_bad_fcs,
    output wire [2:0]   stat_rx_fragment,
    output wire         stat_rx_jabber,
    output wire         stat_rx_oversize,
    output wire         stat_rx_packet_large,
    output wire [2:0]   stat_rx_packet_small,
    output reg          stat_rx_pause,
    output reg          stat_rx_user_pause,
    output wire [2:0]   stat_rx_stomped_fcs,
    output wire         stat_rx_toolong,
    output reg  [6:0]   stat_rx_total_bytes,
    output reg  [13:0]  stat_rx_total_good_bytes,
    output reg          stat_rx_total_good_packets,
    output reg  [2:0]   stat_rx_total_packets,
    output wire [2:0]   stat_rx_undersize,
    output wire         stat_tx_bad_fcs,
    output reg          stat_tx_frame_error,
    output reg  [5:0]   stat_tx_total_bytes,
    output reg  [13:0]  stat_tx_total_good_bytes,
    output reg          stat_tx_total_good_packets,
    output reg          stat_tx_total_packets,
    output reg          stat_tx_pause,
    output reg          stat_tx_user_pause,
    output reg  [8:0]   stat_tx_pause_valid,
    output reg          stat_tx_unicast,
    output reg          stat_tx_multicast,
    output reg          stat_tx_broadcast,
    output reg          stat_tx_vlan,
    output reg  [8:0]   stat_rx_pause_valid,
    output reg  [143:0] stat_rx_pause_quanta,
    output reg          stat_rx_unicast,
    output reg          stat_rx_multicast,
    output reg          stat_rx_broadcast,
    output reg          stat_rx_vlan,
    // Dynamic reconfiguration port in the kernel clock
    input  wire         core_drp_reset,
    input  wire [9:0]   drp_addr,
    input  wire [15:0]  drp_di,
    input  wire         drp_en,
    input  wire         drp_we,
    output reg  [15:0]  drp_do,
    output reg          drp_rdy
);

    import "DPI-C" function int  ethernet_flow_dpi_open(input int inst);
    import "DPI-C" function int  ethernet_flow_dpi_write(
        input int inst,
        input bit [511:0] data,
        input bit [63:0] keep,
        input int flags
    );
    import "DPI-C" function int  ethernet_flow_dpi_read(
        input int inst,
        output bit [511:0] data,
        output bit [63:0] keep,
        output int flags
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
    assign stat_tx_local_fault = 1'b0;

    assign stat_rx_bad_code = 3'b0;
    assign stat_rx_fragment = 3'b0;
    assign stat_rx_jabber = 1'b0;
    assign stat_rx_oversize = 1'b0;
    assign stat_rx_packet_large = 1'b0;
    assign stat_rx_packet_small = 3'b0;
    assign stat_rx_stomped_fcs = 3'b0;
    assign stat_rx_toolong = 1'b0;
    assign stat_rx_undersize = 3'b0;
    assign stat_tx_bad_fcs = 1'b0;

    always @(posedge ap_clk) begin
        usr_rx_reset <= sys_reset;
        usr_tx_reset <= sys_reset;
    end

    localparam [63:0] PAUSE_KEEP = {4'h0, 60'hfffffffffffffff};

    // Attribute memory of the DRP with the pause frame fields of the IP configuration.
    // Like in the CMAC IP the own address of the build is the pause source, a build without one uses a locally administered address.
    localparam [47:0] SOURCE_DEFAULT = OWN_ADDRESS != 48'h0 ? OWN_ADDRESS : 48'h0200000000fe | (48'(INSTANCE) << 8);
    reg [15:0] attribute [0:1023];

    initial begin
        for (int i = 0; i < 1024; i++) attribute[i] = 16'h0;
        attribute[10'h006] = 16'h0001;
        attribute[10'h007] = 16'h8808;
        attribute[10'h008] = 16'h0101;
        attribute[10'h0b0] = 16'h8808;
        {attribute[10'h014], attribute[10'h013], attribute[10'h012]} = SOURCE_DEFAULT;
        {attribute[10'h020], attribute[10'h01f], attribute[10'h01e]} = SOURCE_DEFAULT;
        {attribute[10'h026], attribute[10'h025], attribute[10'h024]} = 48'h0180c2000001;
        {attribute[10'h01a], attribute[10'h019], attribute[10'h018]} = 48'h0180c2000001;
    end

    always @(posedge ap_clk) begin
        drp_rdy <= 1'b0;
        if (drp_en) begin
            if (drp_we) attribute[drp_addr] <= drp_di;
            drp_do <= attribute[drp_addr];
            drp_rdy <= 1'b1;
        end
    end

    wire [47:0] source_global = {attribute[10'h014], attribute[10'h013], attribute[10'h012]};
    wire [47:0] source_priority = {attribute[10'h020], attribute[10'h01f], attribute[10'h01e]};

    // A pause frame of 60 bytes, a global pause carries one time, a priority pause the enabled classes and one time per priority.
    function automatic [511:0] pause_frame(input bit pfc_frame, input [8:0] request, input [8:0] enable, input [15:0] quanta,
                                           input [47:0] source);
        reg [511:0] frame;
        integer i;
        begin
            frame = 512'b0;
            frame[0*8 +: 8] = 8'h01;
            frame[1*8 +: 8] = 8'h80;
            frame[2*8 +: 8] = 8'hc2;
            frame[5*8 +: 8] = 8'h01;
            for (i = 0; i < 6; i = i + 1) begin
                frame[(6 + i)*8 +: 8] = source[(5 - i)*8 +: 8];
            end
            frame[12*8 +: 8] = 8'h88;
            frame[13*8 +: 8] = 8'h08;
            frame[14*8 +: 8] = {7'b0, pfc_frame};
            frame[15*8 +: 8] = 8'h01;
            if (!pfc_frame) begin
                frame[16*8 +: 16] = request[8] ? {quanta[7:0], quanta[15:8]} : 16'b0;
            end else begin
                frame[17*8 +: 8] = enable[7:0];
                for (i = 0; i < 8; i = i + 1) begin
                    frame[(18 + 2 * i)*8 +: 16] = request[i] ? {quanta[7:0], quanta[15:8]} : 16'b0;
                end
            end
            pause_frame = frame;
        end
    endfunction

    // Big endian 16 bit field of a frame.
    function automatic [15:0] field(input [511:0] frame, input integer offset);
        field = {frame[offset*8 +: 8], frame[(offset + 1)*8 +: 8]};
    endfunction

    // Opcode of a MAC control frame of one beat at the start of a frame, zero for any other beat.
    function automatic [15:0] control_opcode(input [511:0] frame, input bit last);
        control_opcode = last && frame[47:0] == 48'h010000c28001 && field(frame, 12) == 16'h8808 ? field(frame, 14) : 16'h0;
    endfunction

    // Destination class of a frame from its first beat, broadcast, multicast or unicast, and a VLAN tag.
    function automatic [3:0] frame_kind(input [511:0] frame);
        reg broadcast;
        begin
            broadcast = frame[47:0] == 48'hffffffffffff;
            frame_kind = {field(frame, 12) == 16'h8100, broadcast, frame[0] && !broadcast, !frame[0]};
        end
    endfunction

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

    // TX: write every accepted beat at once, a beat the pipe does not take completely waits in a one entry buffer
    // and blocks the stream until a retry succeeds, so the stub sends one beat per cycle like it receives.
    // A changed pause request sends a frame at the next frame boundary, a held request repeats it after the refresh time.
    bit [511:0] tx_data;
    bit [63:0] tx_keep;
    int tx_last;
    reg tx_pending = 1'b0;
    reg tx_in_frame = 1'b0;
    reg [8:0] pause_req_d = 9'b0;
    reg global_due = 1'b0;
    reg priority_due = 1'b0;
    reg [15:0] refresh_left = 16'd0;
    reg [6:0] tx_bytes;
    reg [31:0] tx_bytes_due;
    reg [31:0] tx_bytes_backlog = 32'd0;
    reg [3:0] tx_kind = 4'b0;
    reg [3:0] tx_kind_now;

    wire [8:0] pause_held = ctl_tx_pause_req & ctl_tx_pause_enable;
    wire [8:0] pause_changed = (ctl_tx_pause_req ^ pause_req_d) & ctl_tx_pause_enable;
    wire pause_now = (global_due || priority_due) && !tx_in_frame && !tx_pending;

    assign tx_axis_tready = connected && ctl_tx_enable && !tx_pending && !pause_now;

    always @(posedge ap_clk) begin
        stat_tx_total_packets <= 1'b0;
        stat_tx_frame_error <= 1'b0;
        stat_tx_total_good_packets <= 1'b0;
        stat_tx_total_good_bytes <= 14'b0;
        tx_bytes = 7'd0;
        stat_tx_pause <= 1'b0;
        stat_tx_user_pause <= 1'b0;
        stat_tx_pause_valid <= 9'b0;
        {stat_tx_vlan, stat_tx_broadcast, stat_tx_multicast, stat_tx_unicast} <= 4'b0;
        pause_req_d <= ctl_tx_pause_req;
        if (sys_reset || !connected) begin
            tx_pending <= 1'b0;
            tx_in_frame <= 1'b0;
            global_due <= 1'b0;
            priority_due <= 1'b0;
            refresh_left <= 16'd0;
        end else begin
            if (pause_held == 9'b0) begin
                refresh_left <= ctl_tx_pause_refresh_timer;
            end else if (refresh_left != 16'd0) begin
                refresh_left <= refresh_left - 1'b1;
            end else begin
                if (pause_held[8]) global_due <= 1'b1;
                if (|pause_held[7:0]) priority_due <= 1'b1;
            end
            if (tx_pending) begin
                result = ethernet_flow_dpi_write(INSTANCE, tx_data, tx_keep, tx_last);
                if (result < 0) $fatal(1, "Ethernet pipe write failed.");
                if (result == 1) tx_pending <= 1'b0;
            end else if (pause_now) begin
                tx_data = pause_frame(!global_due, ctl_tx_pause_req, ctl_tx_pause_enable, ctl_tx_pause_quanta,
                                      global_due ? source_global : source_priority);
                tx_keep = PAUSE_KEEP;
                tx_last = 1;
                result = ethernet_flow_dpi_write(INSTANCE, tx_data, tx_keep, tx_last);
                if (result < 0) $fatal(1, "Ethernet pipe write failed.");
                tx_pending <= result != 1;
                if (global_due) global_due <= 1'b0;
                else priority_due <= 1'b0;
                refresh_left <= ctl_tx_pause_refresh_timer;
                stat_tx_pause <= global_due;
                stat_tx_user_pause <= !global_due;
                stat_tx_pause_valid <= global_due ? 9'h100 : {1'b0, ctl_tx_pause_enable[7:0]};
                stat_tx_multicast <= 1'b1;
                stat_tx_total_packets <= 1'b1;
                stat_tx_total_good_packets <= 1'b1;
                tx_bytes = 7'd60;
                stat_tx_total_good_bytes <= 14'd60;
            end else if (tx_axis_tvalid && tx_axis_tready) begin
                tx_in_frame <= !tx_axis_tlast;
                tx_data = tx_axis_tdata;
                tx_keep = tx_axis_tkeep;
                // A frame marked at its last beat leaves with a bad frame check sequence, the pipe carries the mark.
                tx_last = int'(tx_axis_tlast) | (tx_axis_tlast && tx_axis_tuser ? 2 : 0);
                tx_bytes = byte_count(tx_axis_tkeep);
                tx_kind_now = tx_in_frame ? tx_kind : frame_kind(tx_axis_tdata);
                tx_kind <= tx_kind_now;
                if (tx_axis_tlast) {stat_tx_vlan, stat_tx_broadcast, stat_tx_multicast, stat_tx_unicast} <= tx_kind_now;
                result = ethernet_flow_dpi_write(INSTANCE, tx_data, tx_keep, tx_last);
                if (result < 0) $fatal(1, "Ethernet pipe write failed.");
                tx_pending <= result != 1;
                stat_tx_total_packets <= tx_axis_tlast;
                stat_tx_total_good_packets <= tx_axis_tlast && !tx_axis_tuser;
                stat_tx_frame_error <= tx_axis_tlast && tx_axis_tuser;
                stat_tx_total_good_bytes <= tx_bytes;
            end
            if (pause_changed[8]) global_due <= 1'b1;
            if (|pause_changed[7:0]) priority_due <= 1'b1;
        end
        // The byte increment of the MAC holds at most 63, the rest of a full beat waits in a backlog that idle cycles drain.
        tx_bytes_due = tx_bytes_backlog + tx_bytes;
        stat_tx_total_bytes <= tx_bytes_due > 32'd63 ? 6'd63 : tx_bytes_due[5:0];
        tx_bytes_backlog <= tx_bytes_due > 32'd63 ? tx_bytes_due - 32'd63 : 32'd0;
    end

    // RX: present every record for one cycle, the MAC never waits for the receiver.
    // MAC control frames end here, a pause frame loads the timer of each class it names and a request bit holds while its timer runs.
    bit [511:0] rx_data;
    bit [63:0] rx_keep;
    int rx_last;
    reg rx_in_frame = 1'b0;
    reg [15:0] rx_opcode;
    reg [3:0] rx_kind = 4'b0;
    reg [3:0] rx_kind_now;
    reg [15:0] pause_timer [0:8];

    genvar pause_class;
    generate
        for (pause_class = 0; pause_class < 9; pause_class = pause_class + 1) begin : pause_request
            initial pause_timer[pause_class] = 16'd0;
            assign stat_rx_pause_req[pause_class] = pause_timer[pause_class] != 16'd0;
        end
    endgenerate

    always @(posedge ap_clk) begin
        rx_axis_tvalid <= 1'b0;
        stat_rx_pause <= 1'b0;
        stat_rx_user_pause <= 1'b0;
        stat_rx_total_packets <= 3'b0;
        stat_rx_bad_fcs <= 3'b0;
        stat_rx_total_good_packets <= 1'b0;
        stat_rx_total_bytes <= 7'b0;
        stat_rx_total_good_bytes <= 14'b0;
        stat_rx_pause_valid <= 9'b0;
        {stat_rx_vlan, stat_rx_broadcast, stat_rx_multicast, stat_rx_unicast} <= 4'b0;
        for (int i = 0; i < 9; i++) begin
            if (sys_reset || !connected) pause_timer[i] <= 16'd0;
            else if (pause_timer[i] != 16'd0) pause_timer[i] <= pause_timer[i] - 1'b1;
        end
        if (sys_reset || !connected) begin
            rx_in_frame <= 1'b0;
        end else if (ctl_rx_enable) begin
            result = ethernet_flow_dpi_read(INSTANCE, rx_data, rx_keep, rx_last);
            if (result < 0) $fatal(1, "Ethernet pipe read failed.");
            rx_opcode = result == 1 && !rx_in_frame ? control_opcode(rx_data, rx_last == 1) : 16'h0;
            if (result == 1) rx_in_frame <= rx_last == 0;
            if (rx_opcode != 16'h0) begin
                stat_rx_total_packets <= 3'd1;
                stat_rx_total_good_packets <= 1'b1;
                stat_rx_total_bytes <= byte_count(rx_keep);
                stat_rx_total_good_bytes <= byte_count(rx_keep);
                stat_rx_multicast <= 1'b1;
                if (rx_opcode == 16'h0001 && ctl_rx_enable_gpp) begin
                    stat_rx_pause <= 1'b1;
                    pause_timer[8] <= field(rx_data, 16);
                    stat_rx_pause_valid[8] <= 1'b1;
                    stat_rx_pause_quanta[8*16 +: 16] <= field(rx_data, 16);
                end else if (rx_opcode == 16'h0101 && ctl_rx_enable_ppp) begin
                    stat_rx_user_pause <= 1'b1;
                    for (int i = 0; i < 8; i++) begin
                        if (rx_data[17*8 + i]) begin
                            pause_timer[i] <= field(rx_data, 18 + 2 * i);
                            stat_rx_pause_valid[i] <= 1'b1;
                            stat_rx_pause_quanta[i*16 +: 16] <= field(rx_data, 18 + 2 * i);
                        end
                    end
                end
            end else if (result == 1) begin
                rx_kind_now = rx_in_frame ? rx_kind : frame_kind(rx_data);
                rx_kind <= rx_kind_now;
                if (rx_last != 0) {stat_rx_vlan, stat_rx_broadcast, stat_rx_multicast, stat_rx_unicast} <= rx_kind_now;
                rx_axis_tvalid <= 1'b1;
                rx_axis_tdata <= rx_data;
                rx_axis_tkeep <= rx_keep;
                rx_axis_tlast <= rx_last != 0;
                rx_axis_tuser <= (rx_last & 2) != 0;
                stat_rx_total_packets <= {2'b0, rx_last != 0};
                stat_rx_total_good_packets <= rx_last == 1;
                stat_rx_bad_fcs <= {2'b0, (rx_last & 2) != 0};
                stat_rx_total_bytes <= byte_count(rx_keep);
                stat_rx_total_good_bytes <= byte_count(rx_keep);
            end
        end
    end

endmodule
