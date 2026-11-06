/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`include "ethernet_flow_define.v"

// AXI-Lite register map of the kernel, every address is a 32 bit word.
//   0x010 core reset        RW  bit 0 holds the MAC and the FIFOs in reset
//   0x014 counter reset     RW  bit 0 clears every counter
//   0x018 configuration     RO  build parameters
//   0x01c fifo thresholds   RO  RX FIFO pause thresholds in beats
//   0x020 link status       RO  link state bits
//   0x024 control           RW  bit 0 RS-FEC, bit 1 loopback, bit 2 honor received pause, bit 3 request pause,
//                               bits 6:4 priority, bit 7 priority flow control on that priority instead of global pause
//   0x028 pause timing      RW  bits 15:0 pause quanta, bits 31:16 refresh quanta
//   0x02c fifo status       RO  FIFO threshold flags
//   0x030 counters          RO  COUNTER_WORDS consecutive words, the monitor defines their order
// A write takes effect once its address and its data arrived in either order, a read answers one cycle after its address.
module ethernet_flow_control_s_axi #(
    parameter integer COUNTER_WORDS = 39
)(
    input wire          ACLK,
    input wire          ARESETn,
    // AXI signals
    input wire  [11:0]  AWADDR,
    input wire          AWVALID,
    output wire         AWREADY,
    input wire  [31:0]  WDATA,
    input wire  [3:0]   WSTRB,
    input wire          WVALID,
    output wire         WREADY,
    output wire [1:0]   BRESP,
    output wire         BVALID,
    input wire          BREADY,
    input wire  [11:0]  ARADDR,
    input wire          ARVALID,
    output wire         ARREADY,
    output wire [31:0]  RDATA,
    output wire [1:0]   RRESP,
    output wire         RVALID,
    input wire          RREADY,
    // control register signals
    output reg          core_reset,
    output reg          counter_reset,
    output reg  [7:0]   control,
    output reg  [31:0]  pause_timing,
    input wire  [31:0]  configuration,
    input wire  [31:0]  fifo_thresholds,
    input wire  [31:0]  link_status,
    input wire  [7:0]   fifo_status,
    input wire  [COUNTER_WORDS*32-1:0] counters
);

// Word indices of the registers, the counters follow WORD_COUNTERS.
localparam [9:0]
    WORD_CORE_RESET      = 10'h004,
    WORD_COUNTER_RESET   = 10'h005,
    WORD_CONFIGURATION   = 10'h006,
    WORD_FIFO_THRESHOLDS = 10'h007,
    WORD_LINK_STATUS     = 10'h008,
    WORD_CONTROL         = 10'h009,
    WORD_PAUSE_TIMING    = 10'h00a,
    WORD_FIFO_STATUS     = 10'h00b,
    WORD_COUNTERS        = 10'h00c;

// Both pause directions are active at reset, with the pause class of the build.
localparam [7:0]  CONTROL_DEFAULT      = {`ETHERNET_FLOW_PAUSE_CLASS, 2'b11, 1'b0, `ETHERNET_FLOW_RS_FEC};
localparam [31:0] PAUSE_TIMING_DEFAULT = {`ETHERNET_FLOW_PAUSE_REFRESH, `ETHERNET_FLOW_PAUSE_QUANTA};

assign BRESP = 2'b00;
assign RRESP = 2'b00;

// Write channels, the address and the data are held until both arrived, then the response waits for the master.
reg         address_held;
reg  [9:0]  write_word;
reg         data_held;
reg  [31:0] write_data;
reg  [3:0]  write_strobe;
reg         write_done;

wire        write_now  = address_held && data_held && !write_done;
wire [31:0] write_mask = {{8{write_strobe[3]}}, {8{write_strobe[2]}}, {8{write_strobe[1]}}, {8{write_strobe[0]}}};

assign AWREADY = !address_held && !write_done;
assign WREADY  = !data_held && !write_done;
assign BVALID  = write_done;

always @(posedge ACLK) begin
    if (!ARESETn) begin
        address_held <= 1'b0;
        data_held <= 1'b0;
        write_done <= 1'b0;
    end else begin
        if (AWVALID && AWREADY) begin
            address_held <= 1'b1;
            write_word <= AWADDR[11:2];
        end
        if (WVALID && WREADY) begin
            data_held <= 1'b1;
            write_data <= WDATA;
            write_strobe <= WSTRB;
        end
        if (write_now) begin
            address_held <= 1'b0;
            data_held <= 1'b0;
            write_done <= 1'b1;
        end
        if (BVALID && BREADY) begin
            write_done <= 1'b0;
        end
    end
end

always @(posedge ACLK) begin
    if (!ARESETn) begin
        core_reset <= 1'b0;
        counter_reset <= 1'b0;
        control <= CONTROL_DEFAULT;
        pause_timing <= PAUSE_TIMING_DEFAULT;
    end else if (write_now) begin
        case (write_word)
            WORD_CORE_RESET:    if (write_strobe[0]) core_reset <= write_data[0];
            WORD_COUNTER_RESET: if (write_strobe[0]) counter_reset <= write_data[0];
            WORD_CONTROL:       if (write_strobe[0]) control <= write_data[7:0];
            WORD_PAUSE_TIMING:  pause_timing <= (pause_timing & ~write_mask) | (write_data & write_mask);
            default: ;
        endcase
    end
end

// Read channel, the data is captured with the address and holds until the master takes it.
reg         read_done;
reg  [31:0] read_data;
wire [9:0]  read_word    = ARADDR[11:2];
wire [9:0]  counter_word = read_word - WORD_COUNTERS;
wire        counter_hit  = read_word >= WORD_COUNTERS && counter_word < COUNTER_WORDS;

assign ARREADY = !read_done;
assign RVALID  = read_done;
assign RDATA   = read_data;

always @(posedge ACLK) begin
    if (!ARESETn) begin
        read_done <= 1'b0;
    end else if (ARVALID && ARREADY) begin
        read_done <= 1'b1;
        if (counter_hit) begin
            read_data <= counters[counter_word*32 +: 32];
        end else begin
            case (read_word)
                WORD_CORE_RESET:      read_data <= {31'b0, core_reset};
                WORD_COUNTER_RESET:   read_data <= {31'b0, counter_reset};
                WORD_CONFIGURATION:   read_data <= configuration;
                WORD_FIFO_THRESHOLDS: read_data <= fifo_thresholds;
                WORD_LINK_STATUS:     read_data <= link_status;
                WORD_CONTROL:         read_data <= {24'b0, control};
                WORD_PAUSE_TIMING:    read_data <= pause_timing;
                WORD_FIFO_STATUS:     read_data <= {24'b0, fifo_status};
                default:              read_data <= 32'b0;
            endcase
        end
    end else if (RREADY) begin
        read_done <= 1'b0;
    end
end

endmodule
`default_nettype wire
