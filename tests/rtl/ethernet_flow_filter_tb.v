/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`timescale 1ns/1ps
`default_nettype none

// Verifies which destination addresses the receive filter accepts in every configuration,
// and that the stream, its error mark and its accept flag leave the filter together two cycles later.
module ethernet_flow_filter_tb #(
    parameter integer DATA_WIDTH = 512
)();
    localparam real CLK_PERIOD_NS = 3.103;
    localparam integer GROUPS = 4;
    localparam integer KEEP_WIDTH = DATA_WIDTH / 8;

    localparam [47:0] OWN       = 48'h020000000007;
    localparam [47:0] OTHER     = 48'h020000000009;
    localparam [47:0] BROADCAST = 48'hffffffffffff;
    localparam [47:0] GROUP_A   = 48'h030000000001;
    localparam [47:0] GROUP_B   = 48'h030000000002;
    localparam [47:0] LLDP      = 48'h0180c200000e;

    reg clk = 1'b0;
    reg enable = 1'b0;
    reg broadcast = 1'b1;
    reg all_groups = 1'b0;
    reg [47:0] own_address = 48'b0;
    reg [GROUPS*48-1:0] group_address = {GROUPS*48{1'b0}};
    reg [GROUPS-1:0] group_valid = {GROUPS{1'b0}};

    reg [DATA_WIDTH-1:0] s_tdata = 0;
    reg [KEEP_WIDTH-1:0] s_tkeep = 0;
    reg s_tlast = 1'b0;
    reg s_tuser = 1'b0;
    reg mark = 1'b0;
    reg s_tvalid = 1'b0;
    wire [DATA_WIDTH-1:0] m_tdata;
    wire [KEEP_WIDTH-1:0] m_tkeep;
    wire m_tlast;
    wire m_tuser;
    wire m_tvalid;
    wire m_accept;

    always #(CLK_PERIOD_NS / 2.0) clk = ~clk;

    ethernet_flow_filter #(.GROUPS(GROUPS), .DATA_WIDTH(DATA_WIDTH)) dut (
        .clk(clk),
        .enable(enable),
        .broadcast(broadcast),
        .all_groups(all_groups),
        .own_address(own_address),
        .group_address(group_address),
        .group_valid(group_valid),
        .s_tdata(s_tdata),
        .s_tkeep(s_tkeep),
        .s_tlast(s_tlast),
        .s_tuser(s_tuser),
        .s_tvalid(s_tvalid),
        .m_tdata(m_tdata),
        .m_tkeep(m_tkeep),
        .m_tlast(m_tlast),
        .m_tuser(m_tuser),
        .m_tvalid(m_tvalid),
        .m_accept(m_accept)
    );

    // The first byte on the wire is data bits 7:0 and the most significant byte of the address.
    function automatic [DATA_WIDTH-1:0] beat_to(input [47:0] destination, input [7:0] marker);
        begin
            beat_to = {{(DATA_WIDTH-64){1'b1}}, marker, 8'b0, destination[7:0], destination[15:8], destination[23:16],
                       destination[31:24], destination[39:32], destination[47:40]};
        end
    endfunction

    task automatic check;
        input [47:0] destination;
        input expected;
        input [255:0] name;
        reg [DATA_WIDTH-1:0] beat;
        begin
            beat = beat_to(destination, 8'h5a);
            @(negedge clk);
            s_tdata = beat;
            s_tkeep = {KEEP_WIDTH{1'b1}};
            s_tlast = 1'b1;
            mark = !mark;
            s_tuser = mark;
            s_tvalid = 1'b1;
            @(negedge clk);
            s_tvalid = 1'b0;
            s_tdata = 0;
            @(posedge clk);
            #0.001;
            if (!m_tvalid || m_tdata !== beat || m_tkeep !== {KEEP_WIDTH{1'b1}} || !m_tlast || m_tuser !== mark)
                $fatal(1, "%0s: the beat did not leave the filter two cycles later", name);
            if (m_accept !== expected)
                $fatal(1, "%0s: accept is %0d, expected %0d", name, m_accept, expected);
            @(posedge clk);
            #0.001;
            if (m_tvalid)
                $fatal(1, "%0s: the beat left the filter twice", name);
        end
    endtask

    initial begin
        repeat (3) @(posedge clk);

        // A disabled filter passes every frame.
        check(OTHER, 1'b1, "disabled, other unicast");
        check(GROUP_B, 1'b1, "disabled, group");

        // An enabled filter without an own address passes broadcast only.
        enable = 1'b1;
        check(OTHER, 1'b0, "unset own address, other unicast");
        check(48'b0, 1'b0, "unset own address, zero destination");
        check(BROADCAST, 1'b1, "broadcast");
        check(LLDP, 1'b0, "link local group");
        broadcast = 1'b0;
        check(BROADCAST, 1'b0, "broadcast disabled");
        broadcast = 1'b1;

        // The own address passes, every other unicast address stays out.
        own_address = OWN;
        check(OWN, 1'b1, "own address");
        check(OTHER, 1'b0, "other unicast");

        // A group passes while its entry is valid.
        group_address[2*48 +: 48] = GROUP_A;
        check(GROUP_A, 1'b0, "group entry not valid");
        group_valid[2] = 1'b1;
        check(GROUP_A, 1'b1, "joined group");
        check(GROUP_B, 1'b0, "other group");
        group_address[0 +: 48] = GROUP_B;
        group_valid[0] = 1'b1;
        check(GROUP_B, 1'b1, "second joined group");
        group_valid[2] = 1'b0;
        check(GROUP_A, 1'b0, "left group");

        // All groups passes every group address but no foreign unicast.
        all_groups = 1'b1;
        check(GROUP_A, 1'b1, "all groups, group");
        check(LLDP, 1'b1, "all groups, link local group");
        check(OTHER, 1'b0, "all groups, other unicast");

        $display("PASS: EthernetFlow receive address filter");
        $finish;
    end

    initial begin
        #(CLK_PERIOD_NS * 400.0);
        $fatal(1, "testbench timeout");
    end
endmodule

`default_nettype wire
