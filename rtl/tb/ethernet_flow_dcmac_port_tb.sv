/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps
module ethernet_flow_dcmac_port_tb;
    reg passed = 0;
    reg ap_clk = 0, mac_clk = 0, rst_n = 0;
    always #2 ap_clk = ~ap_clk;
    always #1.28 mac_clk = ~mac_clk;
    reg [11:0] awaddr = 0;
    reg awvalid = 0;
    wire awready;
    reg [31:0] wdata = 0;
    reg [3:0] wstrb = 0;
    reg wvalid = 0;
    wire wready;
    wire [1:0] bresp;
    wire bvalid;
    reg bready = 0;
    reg [11:0] araddr = 0;
    reg arvalid = 0;
    wire arready;
    wire [31:0] rdata;
    wire [1:0] rresp;
    wire rvalid;
    reg rready = 0;
    reg [1023:0] tx_data = 0;
    reg [127:0] tx_keep = 0;
    reg tx_last = 0, tx_user = 0, tx_valid = 0;
    wire tx_ready;
    wire [1023:0] rx_data;
    wire [127:0] rx_keep;
    wire rx_last, rx_user, rx_valid;
    reg rx_ready = 0;
    reg drain_receive = 0;
    wire [511:0] seg_data;
    wire [3:0] seg_ena, seg_sop, seg_eop, seg_err;
    wire [15:0] seg_mty;
    wire seg_valid;
    reg seg_ready = 0;
    reg pause_stop = 0;
    wire paused;
    wire [8:0] honored, pause_request;
    wire flush;
    wire gt_rx_reset;
    reg [3:0] gt_rx_done = 15;
    reg [3:0] gt_tx_done = 15;
    reg gt_startup_reset = 1;
    ethernet_flow_dcmac_port_bd #(
        .RX_FIFO_BYTES(65536), .RX_HIGH_BYTES(16384), .RX_LOW_BYTES(4096),
        .DCMAC_INDEX(1), .DCMAC_PORT(2)
    ) dut (
        .ap_clk(ap_clk), .ap_rst_n(rst_n), .mac_clk(mac_clk), .mac_rst_n(rst_n),
        .s_axi_control_awaddr(awaddr),
        .s_axi_control_awvalid(awvalid),
        .s_axi_control_awready(awready),
        .s_axi_control_wdata(wdata),
        .s_axi_control_wstrb(wstrb),
        .s_axi_control_wvalid(wvalid),
        .s_axi_control_wready(wready),
        .s_axi_control_bresp(bresp),
        .s_axi_control_bvalid(bvalid),
        .s_axi_control_bready(bready),
        .s_axi_control_araddr(araddr),
        .s_axi_control_arvalid(arvalid),
        .s_axi_control_arready(arready),
        .s_axi_control_rdata(rdata),
        .s_axi_control_rresp(rresp),
        .s_axi_control_rvalid(rvalid),
        .s_axi_control_rready(rready),
        .tx_axis_tdata(tx_data), .tx_axis_tkeep(tx_keep), .tx_axis_tlast(tx_last),
        .tx_axis_tuser(tx_user), .tx_axis_tvalid(tx_valid), .tx_axis_tready(tx_ready),
        .rx_axis_tdata(rx_data), .rx_axis_tkeep(rx_keep), .rx_axis_tlast(rx_last),
        .rx_axis_tuser(rx_user), .rx_axis_tvalid(rx_valid), .rx_axis_tready(rx_ready),
        .rx_seg_data_0(seg_data[0 +: 128]),
        .rx_seg_data_1(seg_data[128 +: 128]),
        .rx_seg_data_2(seg_data[256 +: 128]),
        .rx_seg_data_3(seg_data[384 +: 128]),
        .rx_seg_ena_0(seg_ena[0]),
        .rx_seg_ena_1(seg_ena[1]),
        .rx_seg_ena_2(seg_ena[2]),
        .rx_seg_ena_3(seg_ena[3]),
        .rx_seg_eop_0(seg_eop[0]),
        .rx_seg_eop_1(seg_eop[1]),
        .rx_seg_eop_2(seg_eop[2]),
        .rx_seg_eop_3(seg_eop[3]),
        .rx_seg_err_0(seg_err[0]),
        .rx_seg_err_1(seg_err[1]),
        .rx_seg_err_2(seg_err[2]),
        .rx_seg_err_3(seg_err[3]),
        .rx_seg_mty_0(seg_mty[0 +: 4]),
        .rx_seg_mty_1(seg_mty[4 +: 4]),
        .rx_seg_mty_2(seg_mty[8 +: 4]),
        .rx_seg_mty_3(seg_mty[12 +: 4]),
        .tx_seg_data_0(seg_data[0 +: 128]),
        .tx_seg_data_1(seg_data[128 +: 128]),
        .tx_seg_data_2(seg_data[256 +: 128]),
        .tx_seg_data_3(seg_data[384 +: 128]),
        .tx_seg_ena_0(seg_ena[0]),
        .tx_seg_ena_1(seg_ena[1]),
        .tx_seg_ena_2(seg_ena[2]),
        .tx_seg_ena_3(seg_ena[3]),
        .tx_seg_sop_0(seg_sop[0]),
        .tx_seg_sop_1(seg_sop[1]),
        .tx_seg_sop_2(seg_sop[2]),
        .tx_seg_sop_3(seg_sop[3]),
        .tx_seg_eop_0(seg_eop[0]),
        .tx_seg_eop_1(seg_eop[1]),
        .tx_seg_eop_2(seg_eop[2]),
        .tx_seg_eop_3(seg_eop[3]),
        .tx_seg_err_0(seg_err[0]),
        .tx_seg_err_1(seg_err[1]),
        .tx_seg_err_2(seg_err[2]),
        .tx_seg_err_3(seg_err[3]),
        .tx_seg_mty_0(seg_mty[0 +: 4]),
        .tx_seg_mty_1(seg_mty[4 +: 4]),
        .tx_seg_mty_2(seg_mty[8 +: 4]),
        .tx_seg_mty_3(seg_mty[12 +: 4]),
        .rx_seg_valid(seg_valid && seg_ready),
        .tx_seg_valid(seg_valid), .tx_seg_ready(seg_ready),
        .pause_stop(pause_stop), .paused(paused), .pause_honored(honored),
        .tx_pause_req(pause_request), .tx_pause_enable(), .channel_flush(flush),
        .gt_rx_reset(gt_rx_reset), .gt_startup_reset(gt_startup_reset),
        .gt_rx_reset_done_0(gt_rx_done[0]),
        .gt_rx_reset_done_1(gt_rx_done[1]),
        .gt_rx_reset_done_2(gt_rx_done[2]),
        .gt_rx_reset_done_3(gt_rx_done[3]),
        .gt_tx_reset_done_0(gt_tx_done[0]),
        .gt_tx_reset_done_1(gt_tx_done[1]),
        .gt_tx_reset_done_2(gt_tx_done[2]),
        .gt_tx_reset_done_3(gt_tx_done[3])
    );
    task automatic write_register(input [11:0] address, input [31:0] value);
        @(negedge ap_clk);
        awaddr = address;
        awvalid = 1;
        do @(posedge ap_clk); while (!awready);
        @(negedge ap_clk);
        awvalid = 0;
        wdata = value;
        wstrb = 15;
        wvalid = 1;
        do @(posedge ap_clk); while (!wready);
        @(negedge ap_clk);
        wvalid = 0;
        bready = 1;
        do @(posedge ap_clk); while (!bvalid);
        if (bresp != 0) $fatal(1, "AXI write failed");
        @(negedge ap_clk);
        bready = 0;
    endtask
    task automatic expect_register(input [11:0] address, input [31:0] value);
        @(negedge ap_clk);
        araddr = address;
        arvalid = 1;
        do @(posedge ap_clk); while (!arready);
        @(negedge ap_clk);
        arvalid = 0;
        rready = 1;
        do @(posedge ap_clk); while (!rvalid);
        if (rresp != 0 || rdata !== value)
            $fatal(1, "Register %h returned %h instead of %h", address, rdata, value);
        @(negedge ap_clk);
        rready = 0;
    endtask

    integer lengths [0:6] = '{42, 60, 65, 129, 1500, 9000, 9620};
    integer received = 0;
    integer rx_offset = 0;
    integer cycles = 0;
    integer mac_cycles = 0;
    reg in_frame = 0;
    function automatic [7:0] payload(input integer frame, input integer offset);
        payload = offset < lengths[frame] ? (frame * 37 + offset * 13) ^ (offset >> 8) : 0;
    endfunction
    always @(negedge ap_clk) begin
        cycles = cycles + 1;
        rx_ready = drain_receive && cycles % 5 != 0;
    end
    always @(negedge mac_clk) begin
        mac_cycles = mac_cycles + 1;
        seg_ready = mac_cycles % 7 != 0;
    end
    always @(posedge mac_clk) begin
        if (!rst_n || flush) in_frame = 0;
        else begin
            if (in_frame && !seg_valid) $fatal(1, "The port inserted a transmit gap");
            if (paused && seg_valid) $fatal(1, "The port acknowledged pause while offering data");
            if (seg_valid && seg_ready)
                for (integer n = 0; n < 4; n = n + 1)
                    if (seg_ena[n]) in_frame = !seg_eop[n];
        end
    end
    always @(posedge ap_clk) begin : check_receive
        integer length;
        integer bytes;
        if (rst_n && rx_valid && rx_ready) begin
            if (received >= 7) $fatal(1, "An extra frame reached the application");
            length = lengths[received] < 60 ? 60 : lengths[received] > 9216 ? 9216 : lengths[received];
            bytes = length - rx_offset > 128 ? 128 : length - rx_offset;
            for (integer b = 0; b < 128; b = b + 1) begin
                if (rx_keep[b] !== (b < bytes)) $fatal(1, "The port changed keep bits");
                if (b < bytes && rx_data[b*8 +: 8] !== payload(received, rx_offset + b))
                    $fatal(1, "The port changed frame %0d at byte %0d", received, rx_offset + b);
            end
            if (rx_last !== (rx_offset + bytes == length)) $fatal(1, "The port changed a frame boundary");
            if (rx_user !== (rx_last && (received == 5 || received == 6))) $fatal(1, "The port changed an error mark");
            rx_offset = rx_offset + bytes;
            if (rx_last) begin
                received = received + 1;
                rx_offset = 0;
            end
        end
    end
    task automatic send_frame(input integer frame);
        for (integer offset = 0; offset < lengths[frame]; offset = offset + 128) begin
            @(negedge ap_clk);
            for (integer b = 0; b < 128; b = b + 1) begin
                tx_data[b*8 +: 8] = payload(frame, offset + b);
                tx_keep[b] = offset + b < lengths[frame];
            end
            tx_last = offset + 128 >= lengths[frame];
            tx_user = frame == 5 && tx_last;
            tx_valid = 1;
            do @(posedge ap_clk); while (!tx_ready);
            @(negedge ap_clk);
            tx_valid = 0;
            repeat (2) @(posedge ap_clk);
        end
    endtask
    initial begin
        repeat (40) @(negedge ap_clk);
        if (gt_rx_reset !== 1) $fatal(1, "Startup reset did not reach the GT receive lanes");
        gt_startup_reset = 0;
        rst_n = 1;
        repeat (40) @(negedge ap_clk);
        expect_register('h000, 'h45464c57);
        expect_register('h004, 2);
        expect_register('h008, 'h04800c82);
        expect_register('h00c, 'h00200000);
        expect_register('h01c, 'h00800020);
        expect_register('h040, 2);
        expect_register('h048, 'h0102);
        expect_register('h04c, 1);
        expect_register('h050, 0);
        expect_register('h054, 'hff);
        for (integer lane = 0; lane < 4; lane = lane + 1) begin
            gt_rx_done = 15 ^ (1 << lane);
            repeat (8) @(negedge ap_clk);
            expect_register('h054, {24'b0, gt_tx_done, gt_rx_done});
            gt_rx_done = 15;
            gt_tx_done = 15 ^ (1 << lane);
            repeat (8) @(negedge ap_clk);
            expect_register('h054, {24'b0, gt_tx_done, gt_rx_done});
            gt_tx_done = 15;
        end
        write_register('h050, 1);
        if (!gt_rx_reset || flush) $fatal(1, "GT receive reset changed the MAC channel flush");
        gt_rx_done = 0;
        repeat (8) @(negedge ap_clk);
        expect_register('h054, 'hf0);
        gt_startup_reset = 1;
        write_register('h050, 0);
        if (!gt_rx_reset) $fatal(1, "Software released an active GT startup reset");
        gt_startup_reset = 0;
        #1;
        if (gt_rx_reset) $fatal(1, "GT receive reset did not release");
        gt_rx_done = 15;
        repeat (8) @(negedge ap_clk);
        expect_register('h054, 'hff);
        expect_register('h020, 'h40000);
        write_register('h030, 'h10012);
        expect_register('h030, 0);
        write_register('h100, 0);
        write_register('h024, 'hbd);
        repeat (80) @(negedge ap_clk);
        if (honored != 'h108) $fatal(1, "The port selected the wrong pause class");
        fork
            begin
                for (integer f = 0; f < 7; f = f + 1) send_frame(f);
            end
            begin
                wait (in_frame);
                @(negedge mac_clk);
                pause_stop = 1;
                wait (paused);
                repeat (20) @(negedge mac_clk);
                pause_stop = 0;
            end
            begin
                wait (pause_request == 'h008);
                repeat (16) begin
                    @(negedge mac_clk);
                    if (pause_request != 'h008) $fatal(1, "FIFO pressure did not hold the pause request");
                end
                drain_receive = 1;
                wait (pause_request == 0);
            end
        join
        wait (received == 7);
        repeat (100) @(negedge ap_clk);
        expect_register('h400, 7);
        expect_register('h408, 7);
        expect_register('h41c, 1);
        expect_register('h420, 2);
        expect_register('h428, 7);
        expect_register('h430, 7);
        expect_register('h438, 0);
        expect_register('h440, 0);
        expect_register('h448, 0);
        expect_register('h450, 1);
        expect_register('h454, 1);
        expect_register('h464, 20030);
        expect_register('h468, 0);
        expect_register('h46c, 20030);
        expect_register('h470, 0);
        write_register('h024, 'hbc);
        repeat (80) @(negedge ap_clk);
        expect_register('h020, 'h40000);
        write_register('h010, 1);
        repeat (50) @(negedge ap_clk);
        if (!flush) $fatal(1, "Port reset did not flush its MAC channel");
        write_register('h010, 0);
        repeat (50) @(negedge ap_clk);
        if (flush) $fatal(1, "Port reset did not release its MAC channel");
        expect_register('h400, 0);
        expect_register('h408, 0);
        expect_register('h428, 0);
        expect_register('h430, 0);
        expect_register('h464, 0);
        expect_register('h46c, 0);
        passed = 1;
        $display("PASS: DCMAC port registers, padding, guards, FIFOs, pause, counters and reset");
        $finish;
    end
    initial begin
        #2000000;
        $fatal(1, "Port testbench timeout");
    end
endmodule
`default_nettype wire

