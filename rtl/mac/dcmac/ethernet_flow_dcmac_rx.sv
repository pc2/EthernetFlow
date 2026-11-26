/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps

// Frames occupy at least four segments and enabled segments have no gaps.
// Sixteen slots accept four new segments independently of the current output decision.
// The receive FIFO consumes or discards every output beat without backpressure.
module ethernet_flow_dcmac_rx (
    input wire clk,
    input wire rst_n,
    input wire [511:0] seg_data,
    input wire [3:0] seg_ena,
    input wire [3:0] seg_eop,
    input wire [3:0] seg_err,
    input wire [15:0] seg_mty,
    input wire seg_valid,
    output reg [1023:0] m_axis_tdata,
    output reg [127:0] m_axis_tkeep,
    output reg m_axis_tlast,
    output reg m_axis_tuser,
    output reg m_axis_tvalid
);
    reg [511:0] input_data;
    reg [3:0] input_segments, input_eop, input_err;
    reg [15:0] input_empty;
    reg input_valid;
    // Payload and framing enter together, bank selection only uses registered DCMAC signals.
    always @(posedge clk) begin
        input_data <= seg_data;
        input_segments <= seg_ena;
        input_eop <= seg_eop;
        input_err <= seg_err;
        input_empty <= seg_mty;
        input_valid <= rst_n && seg_valid;
    end

    reg [3:0] write_ptr;
    reg [3:0] read_ptr;
    reg [3:0] count;
    reg [3:0] take;
    reg [3:0] next_count;
    reg [3:0] remaining;
    reg [2:0] incoming;
    reg [15:0] eop;
    reg [15:0] err;
    reg [63:0] mty;
    reg [15:0] input_mty;
    wire [3:0] input_ena = input_segments & {4{input_valid}};
    reg last;
    reg marked;
    reg [7:0] bytes;
    reg [7:0] end_select;
    reg [127:0] bank_first [0:3];
    reg [127:0] bank_second [0:3];
    reg [1:0] bank_offset;
    reg assembly_valid;
    reg assembly_last;
    reg assembly_error;
    reg [7:0] assembly_bytes;
    wire [127:0] segments [0:7];

    genvar b;
    generate
        for (b = 0; b < 4; b = b + 1) begin : bank
            localparam [1:0] INDEX = b;
            (* ram_style = "registers" *) reg [127:0] slots [0:3];
            wire [1:0] input_lane = INDEX - write_ptr[1:0];
            wire [1:0] write_row = write_ptr[3:2] + (INDEX < write_ptr[1:0]);
            wire [1:0] first_row = read_ptr[3:2] + (INDEX < read_ptr[1:0]);
            wire [1:0] second_row = first_row + 2'd1;
            wire [1:0] output_bank = bank_offset + INDEX;

            // Every input cycle writes at most one slot in each bank.
            always @(posedge clk) begin
                if (rst_n && input_ena[input_lane])
                    slots[write_row] <= input_data[input_lane*128 +: 128];
                bank_first[b] <= slots[first_row];
                bank_second[b] <= slots[second_row];
            end
            assign segments[b] = bank_first[output_bank];
            assign segments[b+4] = bank_second[output_bank];
        end
    endgenerate

    always @* begin
        last = |eop[7:0];
        take = !last && count >= 8 ? 8 : 0;
        marked = 0;
        bytes = last ? 0 : 128;
        // Unoccupied metadata entries are zero, so an end marker also identifies an occupied slot.
        for (integer n = 0; n < 8; n = n + 1) begin
            end_select[n] = eop[n] && ((eop[7:0] & ((8'b1 << n) - 1'b1)) == 0);
            take = take | ({4{end_select[n]}} & (n + 1));
            marked = marked | (end_select[n] && err[n]);
            bytes = bytes | ({8{end_select[n]}} & ((n + 1) * 16 - mty[n*4 +: 4]));
        end
        incoming = 0;
        input_mty = 0;
        for (integer n = 0; n < 4; n = n + 1) begin
            if (input_ena[n]) begin
                incoming = n + 1;
                input_mty[n*4 +: 4] = input_empty[n*4 +: 4];
            end
        end
        remaining = count - take;
        next_count = remaining + incoming;
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            write_ptr <= 0;
            read_ptr <= 0;
            count <= 0;
            eop <= 0;
            err <= 0;
            mty <= 0;
            bank_offset <= 0;
            assembly_valid <= 0;
            assembly_last <= 0;
            assembly_error <= 0;
            assembly_bytes <= 0;
            m_axis_tvalid <= 0;
            m_axis_tdata <= 0;
            m_axis_tkeep <= 0;
            m_axis_tlast <= 0;
            m_axis_tuser <= 0;
        end else begin
            write_ptr <= write_ptr + incoming;
            read_ptr <= read_ptr + take;
            count <= next_count;
            // Framing metadata stays aligned to the logical head independently of payload bank selection.
            eop <= (eop >> take) | ({12'b0, (input_eop & input_ena)} << remaining);
            err <= (err >> take) | ({12'b0, (input_err & input_ena)} << remaining);
            mty <= (mty >> (take * 4)) | ({48'b0, input_mty} << (remaining * 4));
            bank_offset <= read_ptr[1:0];
            assembly_valid <= take != 0;
            assembly_last <= last;
            assembly_error <= last && marked;
            assembly_bytes <= bytes;
            m_axis_tvalid <= assembly_valid;
            for (integer n = 0; n < 8; n = n + 1)
                m_axis_tdata[n*128 +: 128] <= segments[n];
            for (integer n = 0; n < 128; n = n + 1)
                m_axis_tkeep[n] <= n < assembly_bytes;
            m_axis_tlast <= assembly_last;
            m_axis_tuser <= assembly_error;
        end
    end
endmodule

`default_nettype wire
