/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */
`default_nettype none
`include "ethernet_flow_define.v"

// AXI-Lite register map of the kernel, every address is a 32 bit word.
//   0x000 id                RO  0x45464c57, the characters EFLW
//   0x004 version           RO  version of this register map and of the counter layout
//   0x008 mac               RO  bits 3:0 MAC kind, 15:4 line rate in Gbit/s, 23:16 stream width in bytes, 31:24 supported FEC modes
//   0x00c layout            RO  bits 7:0 PCS lanes, 15:8 FEC lanes, 31:16 counter words
//   0x010 reset             RW  bit 0 holds the MAC and the FIFOs in reset, writing bit 1 returns every setting to its build default
//   0x014 counter reset     RW  bit 0 clears every counter
//   0x018 configuration     RO  build parameters
//   0x01c fifo thresholds   RO  RX FIFO pause thresholds in beats
//   0x020 link status       RO  link state bits
//   0x024 control           RW  bit 1 loopback, bit 2 honor received pause, bit 3 request pause,
//                               bits 6:4 priority, bit 7 priority flow control on that priority instead of global pause
//   0x028 pause timing      RW  bits 15:0 pause quanta, bits 31:16 refresh quanta
//   0x02c fifo status       RO  FIFO threshold flags
//   0x030 drp command       RW  bits 9:0 attribute address of the MAC, bit 16 write, a write starts the access
//   0x034 drp write data    RW  bits 15:0 data of the next write access
//   0x038 drp status        RO  bits 15:0 data of the last read access, bit 31 an access is in progress
//   0x03c drp reset         RW  bit 0 holds the MAC in its DRP reset while attributes change
//   0x040 fec               RW  bits 3:0 FEC mode, the MAC takes it with the next core reset
//   0x044 max frame         RW  bits 13:0 longest transmitted frame in bytes without the frame check sequence
//   0x048 backend           RO  native port in bits 7:0 and shared MAC index in bits 15:8.
//   0x04c capabilities      RO  bit zero indicates host control of the GT receive reset.
//   0x050 GT receive reset  RW  bit zero holds the receive datapath of the port transceivers in reset.
//   0x054 GT reset status   RO  receive reset completion in bits 3:0 and transmit reset completion in bits 7:4.
//   0x100 filter            RW  bit 0 drop frames for addresses not accepted, bit 1 accept broadcast, bit 2 accept every group
//   0x104 own address low   RW  last four bytes of the own unicast address, an address of zero is unset,
//                               the configuration reset loads OWN_ADDRESS_DEFAULT
//   0x108 own address high  RW  bits 15:0 first two bytes of the own unicast address
//   0x110 group table       RW  two words per entry, the low word like the own address, the high word bits 15:0
//                               the first two bytes and bit 31 valid
//   0x400 counters          RO  COUNTER_WORDS consecutive words, the monitor defines their order
// A write takes effect once its address and its data arrived in either order.
// A read answers two cycles after its address, the second cycle selects the word from the registered address.
// With native MAC control, control bit zero enables transmission and CMAC attribute registers are inactive.
module ethernet_flow_control_s_axi #(
    parameter integer COUNTER_WORDS = 185,
    parameter integer FILTER_GROUPS = `ETHERNET_FLOW_RX_FILTER_GROUPS,
    parameter [31:0] VERSION = 32'd1,
    parameter integer HAS_DRP = 1,
    parameter [3:0] FEC_DEFAULT = `ETHERNET_FLOW_FEC,
    parameter [31:0] BACKEND_INFO = 0,
    parameter integer HAS_GT_CONTROL = 0,
    parameter [47:0] OWN_ADDRESS_DEFAULT = 48'b0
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
    output reg  [3:0]   fec_mode,
    output reg  [13:0]  max_frame,
    output reg  [2:0]   filter_control,
    output reg  [47:0]  filter_own_address,
    output wire [FILTER_GROUPS*48-1:0] filter_group_address,
    output reg  [FILTER_GROUPS-1:0]    filter_group_valid,
    input wire  [31:0]  mac_info,
    input wire  [31:0]  layout,
    input wire  [31:0]  configuration,
    input wire  [31:0]  fifo_thresholds,
    input wire  [31:0]  link_status,
    input wire  [7:0]   fifo_status,
    input wire  [COUNTER_WORDS*32-1:0] counters,
    output reg          gt_rx_reset,
    input wire  [7:0]   gt_reset_done,
    // dynamic reconfiguration of the MAC attributes, drp_start pulses with a write to the command
    output reg          drp_start,
    output reg          drp_write,
    output reg  [9:0]   drp_address,
    output reg  [15:0]  drp_write_data,
    output reg          drp_reset,
    input wire          drp_busy,
    input wire  [15:0]  drp_read_data
);

// The host compares the version with its own and refuses a kernel with another register map or counter layout.
localparam [31:0] ID      = 32'h45464c57;

// Word indices of the registers, the counters follow WORD_COUNTERS.
localparam [9:0]
    WORD_ID              = 10'h000,
    WORD_VERSION         = 10'h001,
    WORD_MAC             = 10'h002,
    WORD_LAYOUT          = 10'h003,
    WORD_CORE_RESET      = 10'h004,
    WORD_COUNTER_RESET   = 10'h005,
    WORD_CONFIGURATION   = 10'h006,
    WORD_FIFO_THRESHOLDS = 10'h007,
    WORD_LINK_STATUS     = 10'h008,
    WORD_CONTROL         = 10'h009,
    WORD_PAUSE_TIMING    = 10'h00a,
    WORD_FIFO_STATUS     = 10'h00b,
    WORD_DRP_COMMAND     = 10'h00c,
    WORD_DRP_WRITE_DATA  = 10'h00d,
    WORD_DRP_STATUS      = 10'h00e,
    WORD_DRP_RESET       = 10'h00f,
    WORD_FEC             = 10'h010,
    WORD_MAX_FRAME       = 10'h011,
    WORD_BACKEND_INFO    = 10'h012,
    WORD_CAPABILITIES    = 10'h013,
    WORD_GT_RX_RESET     = 10'h014,
    WORD_GT_RESET_DONE   = 10'h015,
    WORD_FILTER          = 10'h040,
    WORD_OWN_LOW         = 10'h041,
    WORD_OWN_HIGH        = 10'h042,
    WORD_GROUPS          = 10'h044,
    WORD_COUNTERS        = 10'h100;

// Both pause directions are active at reset, with the pause class of the build.
localparam [7:0]  CONTROL_DEFAULT      = {`ETHERNET_FLOW_PAUSE_CLASS, 2'b11, 2'b00};
localparam [31:0] PAUSE_TIMING_DEFAULT = {`ETHERNET_FLOW_PAUSE_REFRESH, `ETHERNET_FLOW_PAUSE_QUANTA};
localparam [13:0] MAX_FRAME_DEFAULT    = `ETHERNET_FLOW_MAX_FRAME;
// An enabled filter starts without any accepted address, so no frame enters before the host configures it.
localparam [2:0]  FILTER_DEFAULT       = {2'b00, `ETHERNET_FLOW_RX_FILTER};

reg [47:0] group_address [0:FILTER_GROUPS-1];

genvar group;
generate
    for (group = 0; group < FILTER_GROUPS; group = group + 1) begin : group_bus
        assign filter_group_address[group*48 +: 48] = group_address[group];
    end
endgenerate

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
wire [9:0]  group_write_word = write_word - WORD_GROUPS;
wire        group_write = write_word >= WORD_GROUPS && group_write_word < 2 * FILTER_GROUPS;
wire [9:0]  group_write_index = group_write_word >> 1;
// A configuration reset applies the defaults in place of the write that requested it.
wire        configuration_reset = !ARESETn || (write_now && write_word == WORD_CORE_RESET && write_strobe[0] && write_data[1]);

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
    end else if (write_now && write_word == WORD_CORE_RESET && write_strobe[0]) begin
        core_reset <= write_data[0];
    end
end

always @(posedge ACLK) begin
    if (configuration_reset) begin
        counter_reset <= 1'b0;
        control <= CONTROL_DEFAULT;
        pause_timing <= PAUSE_TIMING_DEFAULT;
        fec_mode <= FEC_DEFAULT;
        max_frame <= MAX_FRAME_DEFAULT;
        filter_control <= FILTER_DEFAULT;
        filter_own_address <= OWN_ADDRESS_DEFAULT;
        filter_group_valid <= {FILTER_GROUPS{1'b0}};
        drp_start <= 1'b0;
        drp_write <= 1'b0;
        drp_address <= 10'b0;
        drp_write_data <= 16'b0;
        drp_reset <= 1'b0;
        gt_rx_reset <= 1'b0;
    end else if (write_now) begin
        drp_start <= 1'b0;
        if (group_write && !group_write_word[0]) begin
            group_address[group_write_index][31:0] <=
                (group_address[group_write_index][31:0] & ~write_mask) | (write_data & write_mask);
        end else if (group_write) begin
            group_address[group_write_index][47:32] <=
                (group_address[group_write_index][47:32] & ~write_mask[15:0]) | (write_data[15:0] & write_mask[15:0]);
            if (write_strobe[3]) filter_group_valid[group_write_index] <= write_data[31];
        end
        case (write_word)
            WORD_COUNTER_RESET: if (write_strobe[0]) counter_reset <= write_data[0];
            WORD_CONTROL:       if (write_strobe[0]) control <= HAS_DRP ? {write_data[7:1], 1'b0} : {write_data[7:2], 1'b0, write_data[0]};
            WORD_PAUSE_TIMING:  pause_timing <= (pause_timing & ~write_mask) | (write_data & write_mask);
            WORD_FEC:           if (HAS_DRP && write_strobe[0]) fec_mode <= write_data[3:0];
            WORD_MAX_FRAME:     max_frame <= (max_frame & ~write_mask[13:0]) | (write_data[13:0] & write_mask[13:0]);
            WORD_FILTER:        if (write_strobe[0]) filter_control <= write_data[2:0];
            WORD_OWN_LOW:       filter_own_address[31:0] <= (filter_own_address[31:0] & ~write_mask) | (write_data & write_mask);
            WORD_OWN_HIGH:      filter_own_address[47:32] <=
                                    (filter_own_address[47:32] & ~write_mask[15:0]) | (write_data[15:0] & write_mask[15:0]);
            WORD_DRP_COMMAND: if (HAS_DRP) begin
                drp_address <= write_data[9:0];
                drp_write <= write_data[16];
                drp_start <= 1'b1;
            end
            WORD_DRP_WRITE_DATA: if (HAS_DRP) drp_write_data <= (drp_write_data & ~write_mask[15:0]) | (write_data[15:0] & write_mask[15:0]);
            WORD_DRP_RESET:      if (HAS_DRP && write_strobe[0]) drp_reset <= write_data[0];
            WORD_GT_RX_RESET:    if (HAS_GT_CONTROL && write_strobe[0]) gt_rx_reset <= write_data[0];
            default: ;
        endcase
    end else begin
        drp_start <= 1'b0;
    end
end

// Read channel, the address is registered with the handshake and the data holds until the master takes it.
reg         read_pending;
reg         read_done;
reg  [9:0]  read_word;
reg  [31:0] read_data;
wire [9:0]  counter_word = read_word - WORD_COUNTERS;
wire        counter_hit  = read_word >= WORD_COUNTERS && counter_word < COUNTER_WORDS;
wire [9:0]  group_read_word = read_word - WORD_GROUPS;
wire        group_read = read_word >= WORD_GROUPS && group_read_word < 2 * FILTER_GROUPS;
wire [9:0]  group_read_index = group_read_word >> 1;

assign ARREADY = !read_pending && !read_done;
assign RVALID  = read_done;
assign RDATA   = read_data;

always @(posedge ACLK) begin
    if (!ARESETn) begin
        read_pending <= 1'b0;
        read_done <= 1'b0;
    end else if (ARVALID && ARREADY) begin
        read_pending <= 1'b1;
        read_word <= ARADDR[11:2];
    end else if (read_pending) begin
        read_pending <= 1'b0;
        read_done <= 1'b1;
        if (counter_hit) begin
            read_data <= counters[counter_word*32 +: 32];
        end else if (group_read && !group_read_word[0]) begin
            read_data <= group_address[group_read_index][31:0];
        end else if (group_read) begin
            read_data <= {filter_group_valid[group_read_index], 15'b0, group_address[group_read_index][47:32]};
        end else begin
            case (read_word)
                WORD_ID:              read_data <= ID;
                WORD_VERSION:         read_data <= VERSION;
                WORD_MAC:             read_data <= mac_info;
                WORD_LAYOUT:          read_data <= layout;
                WORD_CORE_RESET:      read_data <= {31'b0, core_reset};
                WORD_COUNTER_RESET:   read_data <= {31'b0, counter_reset};
                WORD_CONFIGURATION:   read_data <= configuration;
                WORD_FIFO_THRESHOLDS: read_data <= fifo_thresholds;
                WORD_LINK_STATUS:     read_data <= link_status;
                WORD_CONTROL:         read_data <= {24'b0, control};
                WORD_PAUSE_TIMING:    read_data <= pause_timing;
                WORD_FIFO_STATUS:     read_data <= {24'b0, fifo_status};
                WORD_DRP_COMMAND:     read_data <= {15'b0, drp_write, 6'b0, drp_address};
                WORD_DRP_WRITE_DATA:  read_data <= {16'b0, drp_write_data};
                WORD_DRP_STATUS:      read_data <= {drp_busy, 15'b0, drp_read_data};
                WORD_DRP_RESET:       read_data <= {31'b0, drp_reset};
                WORD_FEC:             read_data <= {28'b0, fec_mode};
                WORD_MAX_FRAME:       read_data <= {18'b0, max_frame};
                WORD_BACKEND_INFO:    read_data <= BACKEND_INFO;
                WORD_CAPABILITIES:    read_data <= HAS_GT_CONTROL ? 32'd1 : 32'd0;
                WORD_GT_RX_RESET:     read_data <= {31'b0, gt_rx_reset};
                WORD_GT_RESET_DONE:   read_data <= HAS_GT_CONTROL ? {24'b0, gt_reset_done} : 32'd0;
                WORD_FILTER:          read_data <= {29'b0, filter_control};
                WORD_OWN_LOW:         read_data <= filter_own_address[31:0];
                WORD_OWN_HIGH:        read_data <= {16'b0, filter_own_address[47:32]};
                default:              read_data <= 32'b0;
            endcase
        end
    end else if (RREADY) begin
        read_done <= 1'b0;
    end
end

endmodule
`default_nettype wire
