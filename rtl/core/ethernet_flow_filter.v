/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps

// Receive address filter in front of the RX FIFO, in the MAC receive clock domain.
// The stream passes two register stages while the destination address of every beat is compared,
// so the comparison of all entries does not limit the MAC clock.
// m_accept belongs to the beat on the output and decides at the first beat of a frame whether the frame may enter.
// A frame enters while the filter is disabled, or when its destination is the own address, broadcast with
// broadcast set, any group address with all_groups set, or a valid group entry.
// An address is the 48 bit value with the first byte on the wire as its most significant byte,
// an own address of zero is unset.
module ethernet_flow_filter #(
    parameter integer GROUPS = 32,
    parameter integer DATA_WIDTH = 512
)(
    input wire                  clk,
    input wire                  enable,
    input wire                  broadcast,
    input wire                  all_groups,
    input wire  [47:0]          own_address,
    input wire  [GROUPS*48-1:0] group_address,
    input wire  [GROUPS-1:0]    group_valid,

    input wire  [DATA_WIDTH-1:0] s_tdata,
    input wire  [DATA_WIDTH/8-1:0] s_tkeep,
    input wire                  s_tlast,
    input wire                  s_tuser,
    input wire                  s_tvalid,

    output reg  [DATA_WIDTH-1:0] m_tdata,
    output reg  [DATA_WIDTH/8-1:0] m_tkeep,
    output reg                  m_tlast,
    output reg                  m_tuser,
    output reg                  m_tvalid,
    output reg                  m_accept
);

wire [47:0] destination = {s_tdata[7:0], s_tdata[15:8], s_tdata[23:16], s_tdata[31:24], s_tdata[39:32], s_tdata[47:40]};

reg [DATA_WIDTH-1:0] data_1;
reg [DATA_WIDTH/8-1:0] keep_1;
reg              last_1;
reg              user_1;
reg              valid_1 = 1'b0;
reg              own_hit;
reg              broadcast_hit;
reg              group_bit;
reg [GROUPS-1:0] group_hit;

initial m_tvalid = 1'b0;

integer i;
always @(posedge clk) begin
    data_1 <= s_tdata;
    keep_1 <= s_tkeep;
    last_1 <= s_tlast;
    user_1 <= s_tuser;
    valid_1 <= s_tvalid;
    own_hit <= own_address != 48'b0 && destination == own_address;
    broadcast_hit <= &destination;
    group_bit <= destination[40];
    for (i = 0; i < GROUPS; i = i + 1) begin
        group_hit[i] <= group_valid[i] && destination == group_address[i*48 +: 48];
    end

    m_tdata <= data_1;
    m_tkeep <= keep_1;
    m_tlast <= last_1;
    m_tuser <= user_1;
    m_tvalid <= valid_1;
    m_accept <= !enable || own_hit || (broadcast && broadcast_hit) || (all_groups && group_bit) || |group_hit;
end

endmodule
`default_nettype wire
