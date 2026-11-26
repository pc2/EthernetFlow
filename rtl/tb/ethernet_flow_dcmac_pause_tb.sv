/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps
module ethernet_flow_dcmac_pause_tb;
    reg passed = 0;
    reg clk = 0, rst_n = 0;
    always #1.28 clk = ~clk;
    reg [8:0] request = 0;
    reg [2:0] request_id = 0;
    wire [8:0] acknowledge;
    wire [2:0] acknowledge_id;
    reg [53:0] honored = 0;
    reg [5:0] paused = 0;
    wire [5:0] stop;
    ethernet_flow_dcmac_pause dut (
        .clk(clk), .rst_n(rst_n), .rx_pause_req(request), .rx_pause_req_id(request_id),
        .rx_pause_ack(acknowledge), .rx_pause_ack_id(acknowledge_id),
        .honored(honored), .paused(paused), .stop(stop)
    );
    task automatic update_port(input [2:0] id, input [8:0] value);
        @(negedge clk);
        request_id = id;
        request = value;
        @(negedge clk);
        request_id = 7;
        @(negedge clk);
    endtask
    task automatic expect_acknowledgements(input [8:0] port0, input [8:0] port2);
        repeat (2) @(negedge clk);
        repeat (12) begin
            @(negedge clk);
            case (acknowledge_id)
                0: if (acknowledge !== port0) $fatal(1, "Port zero acknowledged before draining");
                2: if (acknowledge !== port2) $fatal(1, "Port two acknowledged the wrong classes");
                default: if (acknowledge !== 0) $fatal(1, "Pause acknowledgement leaked between ports");
            endcase
        end
    endtask
    initial begin
        repeat (5) @(negedge clk);
        honored[0 +: 9] = 'h100;
        honored[18 +: 9] = 'h108;
        rst_n = 1;
        update_port(0, 'h100);
        update_port(2, 'h009);
        if (stop !== 'b000101) $fatal(1, "Requests were not retained per port");
        expect_acknowledgements(0, 1);
        paused[2] = 1;
        expect_acknowledgements(0, 9);
        paused[0] = 1;
        expect_acknowledgements('h100, 9);
        update_port(0, 0);
        if (stop !== 'b000100) $fatal(1, "Releasing one port affected another port");
        expect_acknowledgements(0, 9);
        honored = 0;
        paused = 0;
        @(negedge clk);
        if (stop !== 0) $fatal(1, "Disabling pause did not open the gates");
        expect_acknowledgements(0, 9);
        @(negedge clk);
        rst_n = 0;
        repeat (3) @(negedge clk);
        if (stop !== 0 || acknowledge !== 0) $fatal(1, "Reset retained a pause request");
        passed = 1;
        $display("PASS: DCMAC pause routing, delayed acknowledgement, ignored classes and reset");
        $finish;
    end
    initial begin
        #10000;
        $fatal(1, "Pause testbench timeout");
    end
endmodule
`default_nettype wire
