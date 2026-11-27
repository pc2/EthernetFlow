/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`timescale 1ns/1ps
`default_nettype none

// Verifies the DRP bridge against the simulation model of the CMAC hard block, the kernel clock runs at 300 MHz
// and the DRP clock at 100 MHz like the free running clock of the platform.
// The attribute addresses of the pause frame fields read the values the MAC was built with, the source addresses
// of both pause classes take new values and read them back, a start during an access is ignored,
// and the DRP reset request reaches the MAC.
module ethernet_flow_drp_tb();
    localparam real CLK_PERIOD_NS = 3.333;
    localparam real DRP_CLK_PERIOD_NS = 10.0;
    localparam integer TIMEOUT_CYCLES = 200;

    reg clk = 1'b0;
    reg drp_clk = 1'b0;
    reg rst = 1'b1;
    reg drp_rst = 1'b1;
    reg start = 1'b0;
    reg write = 1'b0;
    reg [9:0] address = 10'b0;
    reg [15:0] write_data = 16'b0;
    reg reset_request = 1'b0;
    wire busy;
    wire [15:0] read_data;
    wire core_drp_reset;
    wire [9:0] drp_addr;
    wire [15:0] drp_di;
    wire drp_en;
    wire drp_we;
    wire [15:0] drp_do;
    wire drp_rdy;

    integer cycles;
    reg [15:0] value;

    always #(CLK_PERIOD_NS / 2.0) clk = ~clk;
    always #(DRP_CLK_PERIOD_NS / 2.0) drp_clk = ~drp_clk;

    ethernet_flow_drp dut (
        .clk(clk),
        .rst(rst),
        .start(start),
        .write(write),
        .address(address),
        .write_data(write_data),
        .reset_request(reset_request),
        .busy(busy),
        .read_data(read_data),
        .drp_clk(drp_clk),
        .drp_rst(drp_rst),
        .core_drp_reset(core_drp_reset),
        .drp_addr(drp_addr),
        .drp_di(drp_di),
        .drp_en(drp_en),
        .drp_we(drp_we),
        .drp_do(drp_do),
        .drp_rdy(drp_rdy)
    );

    // The pause frame fields as the IP configuration of the kernel sets them, both sources distinct.
    CMACE4 #(
        .CTL_TX_DA_GPP(48'h0180c2000001),
        .CTL_TX_DA_PPP(48'h0180c2000001),
        .CTL_TX_SA_GPP(48'h0200000000fe),
        .CTL_TX_SA_PPP(48'h0200000001fe),
        .CTL_TX_ETHERTYPE_GPP(16'h8808),
        .CTL_TX_ETHERTYPE_PPP(16'h8808),
        .CTL_TX_OPCODE_GPP(16'h0001),
        .CTL_TX_OPCODE_PPP(16'h0101)
    ) cmac (
        .DRP_CLK(drp_clk),
        .DRP_ADDR(drp_addr),
        .DRP_DI(drp_di),
        .DRP_EN(drp_en),
        .DRP_WE(drp_we),
        .DRP_DO(drp_do),
        .DRP_RDY(drp_rdy),
        .RX_RESET(core_drp_reset),
        .TX_RESET(core_drp_reset),
        .RX_SERDES_RESET({10{core_drp_reset}})
    );

    task automatic access;
        input [9:0] target;
        input is_write;
        input [15:0] data;
        begin
            @(negedge clk);
            address = target;
            write = is_write;
            write_data = data;
            start = 1'b1;
            @(negedge clk);
            start = 1'b0;
            if (!busy) $fatal(1, "access to 0x%03h did not start", target);
            cycles = 0;
            while (busy && cycles < TIMEOUT_CYCLES) begin
                @(negedge clk);
                cycles = cycles + 1;
            end
            if (busy) $fatal(1, "access to 0x%03h did not finish", target);
            value = read_data;
        end
    endtask

    task automatic expect_attribute;
        input [9:0] target;
        input [15:0] expected;
        begin
            access(target, 1'b0, 16'b0);
            if (value !== expected)
                $fatal(1, "attribute 0x%03h reads 0x%04h, expected 0x%04h", target, value, expected);
        end
    endtask

    initial begin
        // glbl holds the xpm synchronizers and the MAC model in reset for the first 100 ns.
        #120;
        @(negedge clk);
        rst = 1'b0;
        @(negedge drp_clk);
        drp_rst = 1'b0;
        repeat (4) @(negedge clk);

        // The addresses of PG203 hold the fields the MAC was built with.
        expect_attribute(10'h006, 16'h0001);
        expect_attribute(10'h007, 16'h8808);
        expect_attribute(10'h008, 16'h0101);
        expect_attribute(10'h0b0, 16'h8808);
        expect_attribute(10'h012, 16'h00fe);
        expect_attribute(10'h013, 16'h0000);
        expect_attribute(10'h014, 16'h0200);
        expect_attribute(10'h01e, 16'h01fe);
        expect_attribute(10'h01f, 16'h0000);
        expect_attribute(10'h020, 16'h0200);
        expect_attribute(10'h018, 16'h0001);
        expect_attribute(10'h019, 16'hc200);
        expect_attribute(10'h01a, 16'h0180);

        // The DRP reset holds the MAC while both sources change to 02:00:00:00:01:02.
        reset_request = 1'b1;
        cycles = 0;
        while (!core_drp_reset && cycles < TIMEOUT_CYCLES) begin
            @(negedge drp_clk);
            cycles = cycles + 1;
        end
        if (!core_drp_reset) $fatal(1, "the DRP reset request did not reach the MAC");
        access(10'h012, 1'b1, 16'h0102);
        access(10'h013, 1'b1, 16'h0000);
        access(10'h014, 1'b1, 16'h0200);
        access(10'h01e, 1'b1, 16'h0102);
        access(10'h01f, 1'b1, 16'h0000);
        access(10'h020, 1'b1, 16'h0200);
        reset_request = 1'b0;
        expect_attribute(10'h012, 16'h0102);
        expect_attribute(10'h013, 16'h0000);
        expect_attribute(10'h014, 16'h0200);
        expect_attribute(10'h01e, 16'h0102);
        expect_attribute(10'h01f, 16'h0000);
        expect_attribute(10'h020, 16'h0200);
        // The opcode next to the sources stays untouched.
        expect_attribute(10'h008, 16'h0101);

        // A start during an access does not begin a second one, the first one still answers.
        @(negedge clk);
        address = 10'h007;
        write = 1'b0;
        start = 1'b1;
        @(negedge clk);
        address = 10'h008;
        @(negedge clk);
        start = 1'b0;
        cycles = 0;
        while (busy && cycles < TIMEOUT_CYCLES) begin
            @(negedge clk);
            cycles = cycles + 1;
        end
        if (busy || read_data !== 16'h8808) $fatal(1, "a start during an access changed it, read 0x%04h", read_data);
        repeat (40) @(negedge clk);
        if (busy) $fatal(1, "an ignored start began another access");

        $display("PASS: EthernetFlow DRP bridge on the CMAC model");
        $finish;
    end

    initial begin
        #(CLK_PERIOD_NS * 20000.0);
        $fatal(1, "testbench timeout");
    end
endmodule

`default_nettype wire
