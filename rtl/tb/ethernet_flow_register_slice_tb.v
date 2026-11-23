/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`timescale 1ns/1ps
`default_nettype none

// Verifies that the slice takes nothing in reset, that it moves one beat per cycle while the output takes every beat,
// and that every beat leaves once and in order under random input gaps and output stalls.
module ethernet_flow_register_slice_tb();
    localparam real CLK_PERIOD_NS = 3.333;
    localparam integer WIDTH = 32;
    localparam integer STEADY_BEATS = 1000;
    localparam integer RANDOM_BEATS = 20000;

    reg clk = 1'b0;
    reg rst_n = 1'b0;
    reg [WIDTH-1:0] s_data = 0;
    reg s_valid = 1'b0;
    wire s_ready;
    wire [WIDTH-1:0] m_data;
    wire m_valid;
    reg m_ready = 1'b0;

    always #(CLK_PERIOD_NS / 2.0) clk = ~clk;

    ethernet_flow_register_slice #(.WIDTH(WIDTH)) dut (
        .clk(clk),
        .rst_n(rst_n),
        .s_data(s_data),
        .s_valid(s_valid),
        .s_ready(s_ready),
        .m_data(m_data),
        .m_valid(m_valid),
        .m_ready(m_ready)
    );

    // Every beat carries its index, the input offers beats up to the total and holds a beat until the slice takes it.
    integer sent = 0;
    integer received = 0;
    integer total = 0;
    integer stalls = 0;
    integer valid_percent = 100;
    integer ready_percent = 100;

    always @(posedge clk) begin
        if (!rst_n && s_ready) $fatal(1, "the input was ready in reset");
        if (rst_n && s_valid && !s_ready) stalls = stalls + 1;
        if (s_valid && s_ready) sent = sent + 1;
        if (m_valid && m_ready) begin
            if (m_data !== received[WIDTH-1:0]) $fatal(1, "beat %0d left as beat %0d", received, m_data);
            received = received + 1;
        end
    end

    always @(negedge clk) begin
        if (!s_valid || s_data !== sent[WIDTH-1:0]) begin
            s_data = sent[WIDTH-1:0];
            s_valid = !rst_n || (sent < total && {$random} % 100 < valid_percent);
        end
        m_ready = {$random} % 100 < ready_percent;
    end

    task automatic wait_received;
        input integer count;
        integer cycles;
        begin
            cycles = 0;
            while (received < count) begin
                @(posedge clk);
                cycles = cycles + 1;
                if (cycles > 10 * count) $fatal(1, "%0d of %0d beats left the slice", received, count);
            end
            repeat (4) @(negedge clk);
            if (sent !== count || received !== count) $fatal(1, "%0d beats entered and %0d left, expected %0d", sent, received, count);
        end
    endtask

    initial begin
        // The input offers a beat during the reset, the slice must not take it.
        repeat (4) @(negedge clk);
        if (sent !== 0) $fatal(1, "the slice took a beat in reset");
        rst_n = 1'b1;

        // Without stalls at the output the input waits only in the cycle after the reset.
        total = STEADY_BEATS;
        wait_received(total);
        if (stalls !== 1) $fatal(1, "the input waited %0d cycles while the output took every beat", stalls);

        // Random gaps at the input and stalls at the output keep every beat and its order.
        valid_percent = 60;
        ready_percent = 50;
        total = STEADY_BEATS + RANDOM_BEATS;
        wait_received(total);

        $display("PASS: EthernetFlow register slice");
        $finish;
    end

    initial begin
        #(CLK_PERIOD_NS * 1000000.0);
        $fatal(1, "testbench timeout");
    end
endmodule

`default_nettype wire
