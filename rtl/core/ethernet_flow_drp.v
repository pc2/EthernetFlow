/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps

// Carries one access at a time from the register block in the kernel clock to the dynamic reconfiguration port
// of the MAC in its DRP clock and the result back.
// A start while busy is ignored, busy clears once the result arrived and both handshakes are idle again.
// The DRP reset request crosses as a level, the MAC must be held in that reset while its attributes change.
module ethernet_flow_drp (
    input wire         clk,
    input wire         rst,
    input wire         start,
    input wire         write,
    input wire  [9:0]  address,
    input wire  [15:0] write_data,
    input wire         reset_request,
    output reg         busy,
    output reg  [15:0] read_data,

    input wire         drp_clk,
    input wire         drp_rst,
    output wire        core_drp_reset,
    output reg  [9:0]  drp_addr,
    output reg  [15:0] drp_di,
    output reg         drp_en,
    output reg         drp_we,
    input wire  [15:0] drp_do,
    input wire         drp_rdy
);

// Kernel clock, the request handshake and the result.
reg         request_send;
reg  [26:0] request_data;
wire        request_rcv;
reg         result_seen;
wire        result_req;
wire [15:0] result_data;

always @(posedge clk) begin
    if (rst) begin
        busy <= 1'b0;
        request_send <= 1'b0;
        result_seen <= 1'b0;
        read_data <= 16'b0;
    end else begin
        if (start && !busy) begin
            busy <= 1'b1;
            request_send <= 1'b1;
            request_data <= {write, address, write_data};
            result_seen <= 1'b0;
        end else if (busy) begin
            if (request_send && request_rcv) begin
                request_send <= 1'b0;
            end
            if (result_req) begin
                read_data <= result_data;
                result_seen <= 1'b1;
            end
            if (result_seen && !request_send && !request_rcv) begin
                busy <= 1'b0;
            end
        end
    end
end

wire        request_req;
wire [26:0] request_out;

xpm_cdc_handshake #(
    .DEST_EXT_HSK   (0),
    .DEST_SYNC_FF   (4),
    .INIT_SYNC_FF   (1),
    .SIM_ASSERT_CHK (0),
    .SRC_SYNC_FF    (4),
    .WIDTH          (27)
) request_sync (
    .src_clk    (clk),
    .src_in     (request_data),
    .src_send   (request_send),
    .src_rcv    (request_rcv),
    .dest_clk   (drp_clk),
    .dest_out   (request_out),
    .dest_req   (request_req),
    .dest_ack   (1'b0)
);

// DRP clock, one access per request, the result returns once the previous result handshake is idle.
localparam [1:0] IDLE = 2'd0, ACCESS = 2'd1, RESULT = 2'd2;
reg  [1:0]  state;
reg         request_req_d;
reg         result_send;
reg  [15:0] result_hold;
wire        result_rcv;

always @(posedge drp_clk) begin
    if (drp_rst) begin
        state <= IDLE;
        request_req_d <= 1'b0;
        result_send <= 1'b0;
        drp_en <= 1'b0;
        drp_we <= 1'b0;
    end else begin
        request_req_d <= request_req;
        drp_en <= 1'b0;
        drp_we <= 1'b0;
        if (result_send && result_rcv) begin
            result_send <= 1'b0;
        end
        case (state)
            IDLE: begin
                if (request_req && !request_req_d) begin
                    drp_we <= request_out[26];
                    drp_addr <= request_out[25:16];
                    drp_di <= request_out[15:0];
                    drp_en <= 1'b1;
                    state <= ACCESS;
                end
            end
            ACCESS: begin
                if (drp_rdy) begin
                    result_hold <= drp_do;
                    state <= RESULT;
                end
            end
            RESULT: begin
                if (!result_send && !result_rcv) begin
                    result_send <= 1'b1;
                    state <= IDLE;
                end
            end
            default: state <= IDLE;
        endcase
    end
end

xpm_cdc_handshake #(
    .DEST_EXT_HSK   (0),
    .DEST_SYNC_FF   (4),
    .INIT_SYNC_FF   (1),
    .SIM_ASSERT_CHK (0),
    .SRC_SYNC_FF    (4),
    .WIDTH          (16)
) result_sync (
    .src_clk    (drp_clk),
    .src_in     (result_hold),
    .src_send   (result_send),
    .src_rcv    (result_rcv),
    .dest_clk   (clk),
    .dest_out   (result_data),
    .dest_req   (result_req),
    .dest_ack   (1'b0)
);

xpm_cdc_single #(
    .DEST_SYNC_FF   (4),
    .INIT_SYNC_FF   (1),
    .SIM_ASSERT_CHK (0),
    .SRC_INPUT_REG  (1)
) reset_sync (
    .src_clk    (clk),
    .src_in     (reset_request),
    .dest_clk   (drp_clk),
    .dest_out   (core_drp_reset)
);

endmodule
`default_nettype wire
