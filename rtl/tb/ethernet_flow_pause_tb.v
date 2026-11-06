/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`timescale 1ns/1ps
`default_nettype none

// Verifies the pause request from the FIFO thresholds, the minimum hold time of the request,
// the gate that stops the transmit stream at a frame boundary on a received pause,
// and the priority flow control class that the request uses and that a received pause must match.
module ethernet_flow_pause_tb();
    localparam real CLK_PERIOD_NS = 3.103;

    reg clk = 1'b0;
    reg rst = 1'b1;
    reg tx_pause_enable = 1'b1;
    reg rx_pause_enable = 1'b1;
    reg pfc = 1'b0;
    reg [2:0] pfc_priority = 3'd0;
    reg fifo_rx_prog_full = 1'b0;
    reg fifo_rx_prog_empty = 1'b1;
    reg [8:0] stat_rx_pause_req = 9'b0;
    reg tx_enabled = 1'b1;
    reg s_tvalid = 1'b0;
    wire s_tready;
    wire s_tlast;
    wire m_tvalid;
    reg m_tready = 1'b1;
    wire [8:0] ctl_tx_pause_req;
    wire [8:0] ctl_tx_pause_enable;
    wire pause_requested;
    wire tx_paused;
    reg counter_reset = 1'b0;
    wire [31:0] pause_request_count;
    wire [31:0] tx_paused_count;
    wire [31:0] tx_paused_cycles;

    // Frames of three beats.
    reg [1:0] beat_index = 2'd0;
    assign s_tlast = beat_index == 2'd2;
    always @(posedge clk) begin
        if (rst) beat_index <= 2'd0;
        else if (m_tvalid && m_tready) beat_index <= s_tlast ? 2'd0 : beat_index + 1'b1;
    end

    integer cycles;
    integer accepted;

    always #(CLK_PERIOD_NS / 2.0) clk = ~clk;

    ethernet_flow_pause dut (
        .clk(clk),
        .rst(rst),
        .tx_pause_enable(tx_pause_enable),
        .rx_pause_enable(rx_pause_enable),
        .pfc(pfc),
        .pfc_priority(pfc_priority),
        .fifo_rx_prog_full(fifo_rx_prog_full),
        .fifo_rx_prog_empty(fifo_rx_prog_empty),
        .stat_rx_pause_req(stat_rx_pause_req),
        .tx_enabled(tx_enabled),
        .s_tvalid(s_tvalid),
        .s_tready(s_tready),
        .s_tlast(s_tlast),
        .m_tvalid(m_tvalid),
        .m_tready(m_tready),
        .ctl_tx_pause_req(ctl_tx_pause_req),
        .ctl_tx_pause_enable(ctl_tx_pause_enable),
        .pause_requested(pause_requested),
        .tx_paused(tx_paused),
        .counter_reset(counter_reset),
        .pause_request_count(pause_request_count),
        .tx_paused_count(tx_paused_count),
        .tx_paused_cycles(tx_paused_cycles)
    );

    task automatic wait_for;
        input expected;
        input [255:0] name;
        begin
            cycles = 0;
            while (ctl_tx_pause_req[8] !== expected && cycles < 40) begin
                @(posedge clk);
                #0.001;
                cycles = cycles + 1;
            end
            if (ctl_tx_pause_req[8] !== expected)
                $fatal(1, "%0s: pause request did not become %0d", name, expected);
        end
    endtask

    // Waits for the request bus to show a value.
    task automatic wait_for_request;
        input [8:0] expected;
        input [255:0] name;
        begin
            cycles = 0;
            while (ctl_tx_pause_req !== expected && cycles < 40) begin
                @(posedge clk);
                #0.001;
                cycles = cycles + 1;
            end
            if (ctl_tx_pause_req !== expected)
                $fatal(1, "%0s: pause request is %03h instead of %03h", name, ctl_tx_pause_req, expected);
        end
    endtask

    // A received pause on the given classes must stop the running stream or leave it running.
    task automatic check_received;
        input [8:0] classes;
        input stops;
        input [255:0] name;
        begin
            @(negedge clk);
            stat_rx_pause_req = classes;
            repeat (4) @(posedge clk);
            #0.001;
            if (m_tvalid === stops)
                $fatal(1, "%0s: the stream %0s", name, stops ? "kept running" : "stopped");
            @(negedge clk);
            stat_rx_pause_req = 9'b0;
            repeat (2) @(posedge clk);
            #0.001;
            if (!m_tvalid)
                $fatal(1, "%0s: the stream did not resume", name);
        end
    endtask

    initial begin
        repeat (3) @(posedge clk);
        @(negedge clk);
        rst = 1'b0;
        repeat (20) @(posedge clk);
        #0.001;
        if (ctl_tx_pause_enable !== 9'h100)
            $fatal(1, "only global pause may be enabled");
        if (ctl_tx_pause_req !== 9'b0 || pause_request_count !== 0)
            $fatal(1, "a request was raised without a full FIFO");

        // A FIFO in reset reports both thresholds and requests nothing.
        @(negedge clk);
        fifo_rx_prog_full = 1'b1;
        repeat (30) @(posedge clk);
        #0.001;
        if (ctl_tx_pause_req !== 9'b0 || pause_request_count !== 0)
            $fatal(1, "a FIFO in reset raised a request");
        @(negedge clk);
        fifo_rx_prog_full = 1'b0;

        // A full FIFO raises the global request and nothing else.
        @(negedge clk);
        fifo_rx_prog_full = 1'b1;
        fifo_rx_prog_empty = 1'b0;
        wait_for(1'b1, "request");
        if (ctl_tx_pause_req !== 9'h100 || !pause_requested || pause_request_count !== 1)
            $fatal(1, "request state is wrong");

        // The release waits until the request held for 16 cycles.
        @(negedge clk);
        fifo_rx_prog_full = 1'b0;
        fifo_rx_prog_empty = 1'b1;
        cycles = 0;
        while (ctl_tx_pause_req[8] && cycles < 40) begin
            @(posedge clk);
            #0.001;
            cycles = cycles + 1;
        end
        if (ctl_tx_pause_req[8])
            $fatal(1, "request was not released");
        if (cycles < 14)
            $fatal(1, "request was released after %0d cycles", cycles);
        if (pause_request_count !== 1)
            $fatal(1, "release counted as a request");

        // A full FIFO with pause requests disabled stays silent.
        @(negedge clk);
        tx_pause_enable = 1'b0;
        fifo_rx_prog_full = 1'b1;
        fifo_rx_prog_empty = 1'b0;
        repeat (30) @(posedge clk);
        #0.001;
        if (ctl_tx_pause_req !== 9'b0 || pause_request_count !== 1)
            $fatal(1, "a disabled request was raised");
        @(negedge clk);
        fifo_rx_prog_full = 1'b0;
        fifo_rx_prog_empty = 1'b1;
        tx_pause_enable = 1'b1;
        repeat (20) @(posedge clk);

        // The stream passes while no pause is received.
        @(negedge clk);
        s_tvalid = 1'b1;
        accepted = 0;
        repeat (6) begin
            @(posedge clk);
            #0.001;
            if (!m_tvalid || !s_tready)
                $fatal(1, "stream blocked without a pause");
            accepted = accepted + 1;
        end
        // Six beats ended a frame, the next beat starts one and a pause arrives after it.
        @(posedge clk);
        #0.001;
        if (beat_index !== 2'd1)
            $fatal(1, "frame tracking is off, beat index %0d", beat_index);
        @(negedge clk);
        stat_rx_pause_req = 9'h100;
        // The two remaining beats of the frame still pass.
        repeat (2) begin
            #0.001;
            if (!m_tvalid || !s_tready)
                $fatal(1, "the frame in flight was interrupted");
            @(posedge clk);
            @(negedge clk);
        end
        // Then the gate is closed between frames.
        repeat (10) begin
            #0.001;
            if (m_tvalid || s_tready)
                $fatal(1, "the gate stayed open during a pause");
            @(posedge clk);
            @(negedge clk);
        end
        if (!tx_paused || tx_paused_count !== 1 || tx_paused_cycles < 8)
            $fatal(1, "pause accounting is wrong, count %0d cycles %0d", tx_paused_count, tx_paused_cycles);
        @(negedge clk);
        stat_rx_pause_req = 9'b0;
        @(posedge clk);
        #0.001;
        if (!m_tvalid || !s_tready)
            $fatal(1, "the gate did not reopen");

        // A received pause is ignored when the receiver side is disabled.
        @(negedge clk);
        rx_pause_enable = 1'b0;
        stat_rx_pause_req = 9'h001;
        repeat (8) begin
            @(posedge clk);
            #0.001;
            if (!m_tvalid)
                $fatal(1, "the gate closed with pause handling disabled");
        end
        @(negedge clk);
        stat_rx_pause_req = 9'b0;
        rx_pause_enable = 1'b1;

        // A disabled transmitter blocks the stream between frames without counting a pause.
        @(posedge clk);
        #0.001;
        while (beat_index != 2'd0) begin
            @(posedge clk);
            #0.001;
        end
        @(negedge clk);
        tx_enabled = 1'b0;
        repeat (4) begin
            @(posedge clk);
            #0.001;
            if (m_tvalid)
                $fatal(1, "the stream ran into a disabled transmitter");
        end
        if (tx_paused_count !== 1)
            $fatal(1, "a disabled transmitter counted as a pause");
        @(negedge clk);
        tx_enabled = 1'b1;

        // Global mode stops on every received class.
        check_received(9'h004, 1'b1, "global mode, priority 2");
        check_received(9'h100, 1'b1, "global mode, global pause");

        // Priority flow control on priority 3 enables and requests only that class.
        @(negedge clk);
        pfc = 1'b1;
        pfc_priority = 3'd3;
        repeat (2) @(posedge clk);
        #0.001;
        if (ctl_tx_pause_enable !== 9'h008)
            $fatal(1, "priority 3 is not the enabled class, enable is %03h", ctl_tx_pause_enable);
        @(negedge clk);
        fifo_rx_prog_full = 1'b1;
        fifo_rx_prog_empty = 1'b0;
        wait_for_request(9'h008, "priority request");

        // A class change waits until the request and the release frame are done.
        @(negedge clk);
        pfc_priority = 3'd5;
        repeat (20) @(posedge clk);
        #0.001;
        if (ctl_tx_pause_enable !== 9'h008 || ctl_tx_pause_req !== 9'h008)
            $fatal(1, "the class changed during a request");
        @(negedge clk);
        fifo_rx_prog_full = 1'b0;
        fifo_rx_prog_empty = 1'b1;
        wait_for_request(9'h000, "priority release");
        repeat (10) @(posedge clk);
        #0.001;
        if (ctl_tx_pause_enable !== 9'h008)
            $fatal(1, "the class changed before the release frame could go out");
        repeat (10) @(posedge clk);
        #0.001;
        if (ctl_tx_pause_enable !== 9'h020)
            $fatal(1, "priority 5 did not become the enabled class, enable is %03h", ctl_tx_pause_enable);

        // Priority mode stops on its own priority and on a global pause, other priorities pass.
        check_received(9'h020, 1'b1, "priority mode, own priority");
        check_received(9'h100, 1'b1, "priority mode, global pause");
        check_received(9'h004, 1'b0, "priority mode, priority 2");

        // Back in global mode the request uses the global class again.
        @(negedge clk);
        pfc = 1'b0;
        repeat (2) @(posedge clk);
        #0.001;
        if (ctl_tx_pause_enable !== 9'h100)
            $fatal(1, "global pause is not enabled again");

        $display("PASS: EthernetFlow pause request and transmit gate");
        $finish;
    end

    initial begin
        #(CLK_PERIOD_NS * 1200.0);
        $fatal(1, "testbench timeout");
    end
endmodule

`default_nettype wire
