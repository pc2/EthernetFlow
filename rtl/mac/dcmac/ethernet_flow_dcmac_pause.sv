/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`timescale 1ns/1ps

// The DCMAC polls six port IDs on its shared pause request interface.
// Each request remains associated with its port until that ID is presented again.
// Honored classes acknowledge after the segmented transmitter has drained.
// Registered port decisions precede the shared acknowledgement multiplexer.
module ethernet_flow_dcmac_pause (
    input wire clk,
    input wire rst_n,
    input wire [8:0] rx_pause_req,
    input wire [2:0] rx_pause_req_id,
    output reg [8:0] rx_pause_ack,
    output reg [2:0] rx_pause_ack_id,
    input wire [53:0] honored,
    input wire [5:0] paused,
    output reg [5:0] stop
);
    reg [8:0] requests [0:5];
    reg [8:0] acknowledgements [0:5];
    reg [2:0] poll_id;
    genvar p;
    generate
        for (p = 0; p < 6; p = p + 1) begin : port_request
            always @(posedge clk) begin
                if (!rst_n) begin
                    stop[p] <= 0;
                    acknowledgements[p] <= 0;
                end else begin
                    stop[p] <= |(requests[p] & honored[p*9 +: 9]);
                    acknowledgements[p] <= requests[p] &
                        ({9{paused[p]}} | ~honored[p*9 +: 9]);
                end
            end
        end
    endgenerate

    always @(posedge clk) begin
        if (!rst_n) begin
            for (integer n = 0; n < 6; n = n + 1) requests[n] <= 0;
            poll_id <= 0;
            rx_pause_ack <= 0;
            rx_pause_ack_id <= 0;
        end else begin
            if (rx_pause_req_id < 6) requests[rx_pause_req_id] <= rx_pause_req;
            poll_id <= poll_id == 5 ? 3'd0 : poll_id + 1'b1;
            rx_pause_ack <= acknowledgements[poll_id];
            rx_pause_ack_id <= poll_id;
        end
    end
endmodule

`default_nettype wire
