/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps

// The upstream packet FIFO supplies complete frames with contiguous keep bits.
// Two wide beats provide prefetch storage while each frame starts in segment zero.
// Pause acknowledges only after the active frame and offered transfer have drained.
module ethernet_flow_dcmac_tx (
    input wire clk,
    input wire rst_n,
    input wire [1023:0] s_axis_tdata,
    input wire [127:0] s_axis_tkeep,
    input wire s_axis_tlast,
    input wire s_axis_tuser,
    input wire s_axis_tvalid,
    output wire s_axis_tready,
    input wire pause_requested,
    output wire paused,
    output reg [511:0] seg_data,
    output reg [3:0] seg_ena,
    output reg [3:0] seg_sop,
    output reg [3:0] seg_eop,
    output reg [3:0] seg_err,
    output reg [15:0] seg_mty,
    output reg seg_valid,
    input wire seg_ready
);
    reg [1023:0] data [0:1];
    reg [7:0] ena [0:1];
    reg [7:0] eop [0:1];
    reg [7:0] err [0:1];
    reg [31:0] mty [0:1];
    reg has_upper [0:1];
    reg write_ptr;
    reg read_ptr;
    reg upper_half;
    reg [1:0] count;
    reg in_frame;

    wire [7:0] input_ena;
    wire [7:0] input_eop;
    wire [31:0] input_mty;
    genvar n;
    generate
        for (n = 0; n < 8; n = n + 1) begin : input_segment
            wire following;
            if (n == 7) assign following = 1'b0;
            else assign following = s_axis_tkeep[(n+1)*16];
            assign input_ena[n] = !s_axis_tlast || s_axis_tkeep[n*16];
            assign input_eop[n] = s_axis_tlast && input_ena[n] && !following;
            reg [4:0] bytes;
            always @* begin
                bytes = 0;
                for (integer b = 0; b < 16; b = b + 1)
                    if (s_axis_tkeep[n*16+b]) bytes = b + 1;
            end
            assign input_mty[n*4 +: 4] = input_eop[n] ? 5'd16 - bytes : 4'd0;
        end
    endgenerate

    wire [1023:0] current_data = data[read_ptr];
    wire [7:0] current_ena = ena[read_ptr];
    wire [7:0] current_eop = eop[read_ptr];
    wire [7:0] current_err = err[read_ptr];
    wire [31:0] current_mty = mty[read_ptr];
    wire [3:0] output_eop = upper_half ? current_eop[7:4] : current_eop[3:0];
    wire output_free = !seg_valid || seg_ready;
    wire emit = count != 0 && (!pause_requested || in_frame);
    wire push = s_axis_tvalid && s_axis_tready;
    wire pop = output_free && emit && (upper_half || !has_upper[read_ptr]);

    assign s_axis_tready = rst_n && count < 2;
    assign paused = pause_requested && !in_frame && !seg_valid;

    // Unoccupied entries need no reset because occupancy gates their output.
    always @(posedge clk) begin
        if (push) begin
            data[write_ptr] <= s_axis_tdata;
            ena[write_ptr] <= input_ena;
            eop[write_ptr] <= input_eop;
            err[write_ptr] <= input_eop & {8{s_axis_tuser}};
            mty[write_ptr] <= input_mty;
            has_upper[write_ptr] <= !s_axis_tlast || s_axis_tkeep[64];
        end
        if (!rst_n) begin
            write_ptr <= 0;
            read_ptr <= 0;
            upper_half <= 0;
            count <= 0;
            in_frame <= 0;
            seg_valid <= 0;
            seg_data <= 0;
            seg_ena <= 0;
            seg_sop <= 0;
            seg_eop <= 0;
            seg_err <= 0;
            seg_mty <= 0;
        end else begin
            if (push) write_ptr <= !write_ptr;
            if (pop) read_ptr <= !read_ptr;
            case ({push, pop})
                2'b10: count <= count + 1'b1;
                2'b01: count <= count - 1'b1;
                default: count <= count;
            endcase
            if (output_free) begin
                seg_valid <= emit;
                if (emit) begin
                    upper_half <= !pop;
                    in_frame <= !(|output_eop);
                    seg_data <= upper_half ? current_data[1023:512] : current_data[511:0];
                    seg_ena <= upper_half ? current_ena[7:4] : current_ena[3:0];
                    seg_sop <= {3'b0, !in_frame};
                    seg_eop <= output_eop;
                    seg_err <= upper_half ? current_err[7:4] : current_err[3:0];
                    seg_mty <= upper_half ? current_mty[31:16] : current_mty[15:0];
                end
            end
        end
    end
endmodule

`default_nettype wire
