/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`timescale 1ns/1ps
`default_nettype none
`include "ethernet_flow_define.v"

module ethernet_flow_io_tb #(
    parameter integer DATA_WIDTH = 512,
    parameter integer DCMAC_LOOPBACK = 0
)();
    reg passed = 0;
    localparam integer KEEP_WIDTH = DATA_WIDTH / 8;
    reg ap_clk = 0;
    reg mac_clk = 0;
    reg rst_n = 0;
    always #2 ap_clk = ~ap_clk;
    always #1.28 mac_clk = ~mac_clk;

    reg [DATA_WIDTH-1:0] tx_data = 0;
    reg [KEEP_WIDTH-1:0] tx_keep = 0;
    reg tx_last = 0;
    reg tx_user = 0;
    reg tx_valid = 0;
    wire tx_ready;
    wire [DATA_WIDTH-1:0] rx_data;
    wire [KEEP_WIDTH-1:0] rx_keep;
    wire rx_last;
    wire rx_user;
    wire rx_valid;
    reg rx_ready = 0;
    wire [DATA_WIDTH-1:0] mac_data;
    wire [KEEP_WIDTH-1:0] mac_keep;
    wire mac_last;
    wire mac_user;
    wire mac_valid;
    reg mac_ready = 0;
    wire mac_tx_ready;
    wire [DATA_WIDTH-1:0] mac_rx_data;
    wire [KEEP_WIDTH-1:0] mac_rx_keep;
    wire mac_rx_last;
    wire mac_rx_user;
    wire mac_rx_valid;
    wire rx_dropped;
    wire rx_cut;
    wire rx_filtered;
    reg congestion = 0;
    reg overflow = 0;
    reg drain_receive = 1;
    reg [DATA_WIDTH-1:0] injected_data = 0;
    reg injected_valid = 0;
    reg injected_last = 1;
    wire injecting = congestion || overflow;
    integer congestion_received = 0;
    integer congestion_dropped = 0;
    integer overflow_received = 0;
    integer overflow_cuts = 0;
    reg overflow_closed = 0;
    localparam integer CONGESTION_FRAMES = `ETHERNET_FLOW_RX_FIFO_DEPTH + 32;

    ethernet_flow_io #(.DATA_WIDTH(DATA_WIDTH)) dut (
        .ap_clk(ap_clk), .ap_rst_n(rst_n),
        .tx_axis_tdata(tx_data), .tx_axis_tkeep(tx_keep),
        .tx_axis_tlast(tx_last), .tx_axis_tuser(tx_user),
        .tx_axis_tvalid(tx_valid), .tx_axis_tready(tx_ready),
        .rx_axis_tdata(rx_data), .rx_axis_tkeep(rx_keep),
        .rx_axis_tlast(rx_last), .rx_axis_tuser(rx_user),
        .rx_axis_tvalid(rx_valid), .rx_axis_tready(rx_ready),
        .tx_clk(mac_clk), .mac_tx_tdata(mac_data), .mac_tx_tkeep(mac_keep),
        .mac_tx_tlast(mac_last), .mac_tx_tuser(mac_user),
        .mac_tx_tvalid(mac_valid), .mac_tx_tready(mac_tx_ready),
        .rx_clk(mac_clk), .rx_rst_n(rst_n),
        .mac_rx_tdata(injecting ? injected_data : mac_rx_data),
        .mac_rx_tkeep(injecting ? {KEEP_WIDTH{1'b1}} : mac_rx_keep),
        .mac_rx_tlast(injecting ? injected_last : mac_rx_last),
        .mac_rx_tuser(injecting ? 1'b0 : mac_rx_user),
        .mac_rx_tvalid(injecting ? injected_valid : mac_rx_valid),
        .filter_enable(1'b0), .filter_broadcast(1'b0), .filter_all_groups(1'b0),
        .filter_own_address(48'd0),
        .filter_group_address({(`ETHERNET_FLOW_RX_FILTER_GROUPS*48){1'b0}}),
        .filter_group_valid({`ETHERNET_FLOW_RX_FILTER_GROUPS{1'b0}}),
        .rx_dropped(rx_dropped), .rx_cut(rx_cut), .rx_filtered(rx_filtered)
    );

    generate
        if (DCMAC_LOOPBACK) begin : dcmac
            wire [511:0] data;
            wire [3:0] ena;
            wire [3:0] eop;
            wire [3:0] err;
            wire [15:0] mty;
            wire valid;
            ethernet_flow_dcmac_tx tx (
                .clk(mac_clk), .rst_n(rst_n),
                .s_axis_tdata(mac_data), .s_axis_tkeep(mac_keep),
                .s_axis_tlast(mac_last), .s_axis_tuser(mac_user),
                .s_axis_tvalid(mac_valid), .s_axis_tready(mac_tx_ready),
                .pause_requested(1'b0), .paused(),
                .seg_data(data), .seg_ena(ena), .seg_sop(), .seg_eop(eop),
                .seg_err(err), .seg_mty(mty), .seg_valid(valid), .seg_ready(mac_ready)
            );
            ethernet_flow_dcmac_rx rx (
                .clk(mac_clk), .rst_n(rst_n),
                .seg_data(data), .seg_ena(ena), .seg_eop(eop), .seg_err(err),
                .seg_mty(mty), .seg_valid(valid && mac_ready),
                .m_axis_tdata(mac_rx_data), .m_axis_tkeep(mac_rx_keep),
                .m_axis_tlast(mac_rx_last), .m_axis_tuser(mac_rx_user), .m_axis_tvalid(mac_rx_valid)
            );
        end else begin : ordinary
            assign mac_tx_ready = mac_ready;
            assign mac_rx_data = mac_data;
            assign mac_rx_keep = mac_keep;
            assign mac_rx_last = mac_last;
            assign mac_rx_user = mac_user;
            assign mac_rx_valid = mac_valid && mac_ready;
        end
    endgenerate

    typedef struct packed {
        logic [DATA_WIDTH-1:0] data;
        logic [KEEP_WIDTH-1:0] keep;
        logic last;
        logic user;
    } beat_t;
    beat_t expected[$];
    beat_t received;
    integer sent_frames = 0;
    integer received_frames = 0;
    integer ap_cycles = 0;
    integer mac_cycles = 0;
    reg in_frame = 0;
    function automatic [7:0] congestion_payload(input integer frame, input integer lane);
        congestion_payload = (frame >> ((lane % 4) * 8)) ^ lane;
    endfunction

    always @(negedge ap_clk) begin
        ap_cycles = ap_cycles + 1;
        rx_ready = rst_n && drain_receive && ap_cycles % 5 == 0;
    end

    always @(negedge mac_clk) begin
        mac_cycles = mac_cycles + 1;
        mac_ready = rst_n && mac_cycles % 7 != 0;
    end

    always @(posedge ap_clk) begin
        if (rst_n && tx_valid && tx_ready) begin
            expected.push_back({tx_data, tx_keep, tx_last, tx_user});
            if (tx_last) sent_frames = sent_frames + 1;
        end
        if (rst_n && rx_valid && rx_ready && !injecting) begin
            if (expected.size() == 0) $fatal(1, "an unexpected beat reached the receiver");
            received = expected.pop_front();
            if ({rx_keep, rx_last, rx_user} !== {received.keep, received.last, received.user})
                $fatal(1, "the FIFO path changed a beat at width %0d", DATA_WIDTH);
            for (integer b = 0; b < KEEP_WIDTH; b = b + 1)
                if ((!DCMAC_LOOPBACK || rx_keep[b]) && rx_data[b*8 +: 8] !== received.data[b*8 +: 8])
                    $fatal(1, "the FIFO path changed payload at width %0d", DATA_WIDTH);
            if (rx_last) received_frames = received_frames + 1;
        end
        if (rst_n && rx_valid && rx_ready && congestion) begin
            if (rx_keep !== {KEEP_WIDTH{1'b1}} || !rx_last || rx_user)
                $fatal(1, "Congestion changed a complete admitted frame");
            for (integer b = 0; b < KEEP_WIDTH; b = b + 1)
                if (rx_data[b*8 +: 8] !== congestion_payload(congestion_received, b))
                    $fatal(1, "Congestion reordered or corrupted an admitted frame");
            congestion_received = congestion_received + 1;
        end
        if (rst_n && rx_valid && rx_ready && overflow) begin
            if (overflow_closed) $fatal(1, "A cut frame left trailing beats");
            if (rx_last) begin
                if (!rx_user || rx_keep !== {{(KEEP_WIDTH-1){1'b0}}, 1'b1} || rx_data !== 0)
                    $fatal(1, "A cut frame did not end with its closing error beat");
                overflow_closed = 1;
            end else begin
                if (rx_user || rx_keep !== {KEEP_WIDTH{1'b1}})
                    $fatal(1, "A stalled admission register changed framing");
                for (integer b = 0; b < KEEP_WIDTH; b = b + 1)
                    if (rx_data[b*8 +: 8] !== congestion_payload(overflow_received, b))
                        $fatal(1, "A stalled admission register lost or duplicated payload");
                overflow_received = overflow_received + 1;
            end
        end
    end

    always @(posedge mac_clk) begin
        if (!rst_n) begin
            in_frame = 0;
        end else begin
            if (in_frame && !mac_valid) $fatal(1, "the transmit FIFO stalled inside a frame");
            if (mac_valid && mac_tx_ready) in_frame = !mac_last;
            if (congestion) begin
                if (rx_dropped) congestion_dropped = congestion_dropped + 1;
                if (rx_cut || rx_filtered) $fatal(1, "Congestion cut or filtered a frame");
            end else if (overflow) begin
                if (rx_cut) overflow_cuts = overflow_cuts + 1;
                if (rx_dropped || rx_filtered) $fatal(1, "A partial frame was counted as a whole frame drop");
            end else if (rx_dropped || rx_cut || rx_filtered) $fatal(1, "the receive FIFO lost a frame");
        end
    end

    task automatic send_frame(input integer bytes, input bit marked);
        integer offset;
        integer lane;
        begin
            for (offset = 0; offset < bytes; offset = offset + KEEP_WIDTH) begin
                @(negedge ap_clk);
                for (lane = 0; lane < KEEP_WIDTH; lane = lane + 1) begin
                    tx_data[lane*8 +: 8] = (offset + lane) ^ bytes;
                    tx_keep[lane] = offset + lane < bytes;
                end
                tx_last = offset + KEEP_WIDTH >= bytes;
                tx_user = marked && tx_last;
                tx_valid = 1;
                @(posedge ap_clk);
                while (!tx_ready) @(posedge ap_clk);
                @(negedge ap_clk);
                tx_valid = 0;
                repeat (2) @(negedge ap_clk);
            end
        end
    endtask

    initial begin
        repeat (20) @(negedge ap_clk);
        rst_n = 1;
        repeat (30) @(negedge ap_clk);
        send_frame(60, 0);
        send_frame(64, 0);
        send_frame(65, 1);
        send_frame(127, 0);
        send_frame(128, 1);
        send_frame(129, 0);
        send_frame(1500, 0);
        send_frame(9000, 1);
        send_frame(9600, 0);
        wait (received_frames == sent_frames);
        repeat (30) @(negedge ap_clk);
        if (sent_frames != 9 || expected.size() != 0) $fatal(1, "the FIFO path did not drain");
        congestion = 1;
        drain_receive = 0;
        for (integer frame = 0; frame < CONGESTION_FRAMES; frame = frame + 1) begin
            @(negedge mac_clk);
            for (integer b = 0; b < KEEP_WIDTH; b = b + 1)
                injected_data[b*8 +: 8] = congestion_payload(frame, b);
            injected_valid = 1;
        end
        @(negedge mac_clk);
        injected_valid = 0;
        repeat (30) @(negedge mac_clk);
        if (congestion_dropped == 0) $fatal(1, "Congestion did not exercise frame admission");
        drain_receive = 1;
        wait (congestion_received + congestion_dropped == CONGESTION_FRAMES);
        repeat (30) @(negedge ap_clk);
        if (congestion_received == 0 || congestion_received + congestion_dropped != CONGESTION_FRAMES)
            $fatal(1, "Congestion did not account for every frame");
        congestion = 0;
        overflow = 1;
        drain_receive = 0;
        // An oversized input exercises recovery when the reserved frame space is exhausted.
        for (integer beat = 0; beat < CONGESTION_FRAMES; beat = beat + 1) begin
            @(negedge mac_clk);
            for (integer b = 0; b < KEEP_WIDTH; b = b + 1)
                injected_data[b*8 +: 8] = congestion_payload(beat, b);
            injected_last = beat == CONGESTION_FRAMES - 1;
            injected_valid = 1;
        end
        @(negedge mac_clk);
        injected_valid = 0;
        repeat (30) @(negedge mac_clk);
        if (overflow_cuts != 1) $fatal(1, "The oversized frame was not counted as cut exactly once");
        drain_receive = 1;
        wait (overflow_closed);
        repeat (30) @(negedge ap_clk);
        if (overflow_received == 0 || overflow_received >= CONGESTION_FRAMES)
            $fatal(1, "The oversized frame did not exercise FIFO backpressure");
        passed = 1;
        $display("PASS: EthernetFlow FIFO framing, clock crossing, frame admission and cut frame recovery at width %0d with DCMAC loopback %0d", DATA_WIDTH, DCMAC_LOOPBACK);
        $finish;
    end

    initial begin
        #1000000;
        $fatal(1, "testbench timeout");
    end
endmodule

`default_nettype wire
