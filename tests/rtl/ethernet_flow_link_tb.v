/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`timescale 1ns/1ps
`default_nettype none

// Verifies the bring up sequence, receiver enable after reset, remote fault until aligned,
// transmit enable while aligned and remote fault again when the alignment is lost.
module ethernet_flow_link_tb();
    localparam real CLK_PERIOD_NS = 3.103;

    reg rx_clk = 1'b0;
    reg tx_clk = 1'b1;
    reg rx_rst = 1'b1;
    reg tx_rst = 1'b1;
    reg stat_rx_aligned = 1'b0;
    wire ctl_rx_enable;
    wire ctl_rx_force_resync;
    wire ctl_rx_test_pattern;
    wire ctl_tx_enable;
    wire ctl_tx_send_rfi;
    wire ctl_tx_send_lfi;
    wire ctl_tx_send_idle;
    wire ctl_tx_test_pattern;
    wire rx_aligned_t;

    integer cycles;

    always #(CLK_PERIOD_NS / 2.0) rx_clk = ~rx_clk;
    always #(CLK_PERIOD_NS / 2.0 + 0.3) tx_clk = ~tx_clk;

    ethernet_flow_link dut (
        .rx_clk(rx_clk),
        .rx_rst(rx_rst),
        .stat_rx_aligned(stat_rx_aligned),
        .ctl_rx_enable(ctl_rx_enable),
        .ctl_rx_force_resync(ctl_rx_force_resync),
        .ctl_rx_test_pattern(ctl_rx_test_pattern),
        .tx_clk(tx_clk),
        .tx_rst(tx_rst),
        .ctl_tx_enable(ctl_tx_enable),
        .ctl_tx_send_rfi(ctl_tx_send_rfi),
        .ctl_tx_send_lfi(ctl_tx_send_lfi),
        .ctl_tx_send_idle(ctl_tx_send_idle),
        .ctl_tx_test_pattern(ctl_tx_test_pattern),
        .rx_aligned_t(rx_aligned_t)
    );

    task automatic wait_tx;
        input expected_enable;
        input expected_rfi;
        input [255:0] name;
        begin
            cycles = 0;
            while ((ctl_tx_enable !== expected_enable || ctl_tx_send_rfi !== expected_rfi) && cycles < 20) begin
                @(posedge tx_clk);
                #0.001;
                cycles = cycles + 1;
            end
            if (ctl_tx_enable !== expected_enable || ctl_tx_send_rfi !== expected_rfi)
                $fatal(1, "%0s: enable %0d rfi %0d", name, ctl_tx_enable, ctl_tx_send_rfi);
        end
    endtask

    initial begin
        // The global set reset of the simulation library holds the synchronizers for the first 100 ns.
        #120;
        repeat (3) @(posedge rx_clk);
        #0.001;
        if (ctl_rx_enable !== 1'b0 || ctl_tx_enable !== 1'b0 || ctl_tx_send_rfi !== 1'b0)
            $fatal(1, "outputs are active in reset");
        if (ctl_rx_force_resync || ctl_rx_test_pattern || ctl_tx_send_lfi || ctl_tx_send_idle || ctl_tx_test_pattern)
            $fatal(1, "test and fault modes are active");

        @(negedge rx_clk);
        rx_rst = 1'b0;
        @(negedge tx_clk);
        tx_rst = 1'b0;
        repeat (2) @(posedge rx_clk);
        #0.001;
        if (ctl_rx_enable !== 1'b1)
            $fatal(1, "receiver was not enabled after reset");
        wait_tx(1'b0, 1'b1, "remote fault before alignment");

        @(negedge rx_clk);
        stat_rx_aligned = 1'b1;
        wait_tx(1'b1, 1'b0, "transmit after alignment");

        @(negedge rx_clk);
        stat_rx_aligned = 1'b0;
        wait_tx(1'b0, 1'b1, "remote fault after losing alignment");

        @(negedge rx_clk);
        stat_rx_aligned = 1'b1;
        wait_tx(1'b1, 1'b0, "transmit after realignment");

        $display("PASS: EthernetFlow link bring up");
        $finish;
    end

    initial begin
        #(CLK_PERIOD_NS * 300.0);
        $fatal(1, "testbench timeout");
    end
endmodule

`default_nettype wire
