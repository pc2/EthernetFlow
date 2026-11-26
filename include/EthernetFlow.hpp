/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */

#pragma once

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <iostream>
#include <map>
#include <memory>
#include <optional>
#include <ostream>
#include <stdexcept>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include <sys/stat.h>
#include <unistd.h>

#ifndef ETHERNET_FLOW_NO_XRT
#include <experimental/xrt_ip.h>
#include <xrt/xrt_bo.h>
#include <xrt/xrt_device.h>
#include <xrt/xrt_kernel.h>
#endif

namespace ethernet_flow {

// The register map of the kernel, every address is a 32 bit word.
inline constexpr uint32_t ID_ADDRESS              = 0x000;
inline constexpr uint32_t VERSION_ADDRESS         = 0x004;
inline constexpr uint32_t MAC_INFO_ADDRESS        = 0x008;
inline constexpr uint32_t LAYOUT_ADDRESS          = 0x00c;
inline constexpr uint32_t RESET_ADDRESS           = 0x010;
inline constexpr uint32_t COUNTER_RESET_ADDRESS   = 0x014;
inline constexpr uint32_t CONFIGURATION_ADDRESS   = 0x018;
inline constexpr uint32_t FIFO_THRESHOLDS_ADDRESS = 0x01c;
inline constexpr uint32_t LINK_STATUS_ADDRESS     = 0x020;
inline constexpr uint32_t CONTROL_ADDRESS         = 0x024;
inline constexpr uint32_t PAUSE_TIMING_ADDRESS    = 0x028;
inline constexpr uint32_t FIFO_STATUS_ADDRESS     = 0x02c;
inline constexpr uint32_t DRP_COMMAND_ADDRESS     = 0x030;
inline constexpr uint32_t DRP_WRITE_DATA_ADDRESS  = 0x034;
inline constexpr uint32_t DRP_STATUS_ADDRESS      = 0x038;
inline constexpr uint32_t DRP_RESET_ADDRESS       = 0x03c;
inline constexpr uint32_t FEC_ADDRESS             = 0x040;
inline constexpr uint32_t MAX_FRAME_ADDRESS       = 0x044;
inline constexpr uint32_t FILTER_ADDRESS          = 0x100;
inline constexpr uint32_t FILTER_OWN_ADDRESS      = 0x104;
inline constexpr uint32_t FILTER_GROUPS_ADDRESS   = 0x110;
inline constexpr uint32_t COUNTERS_ADDRESS        = 0x400;

// The kernel names itself and the version of its register map and counter layout, the header accepts only its own version.
inline constexpr uint32_t KERNEL_ID         = 0x45464c57;
inline constexpr uint32_t INTERFACE_VERSION = 1;

// Bit 0 of the reset register holds the core in reset, writing bit 1 returns every setting to its build default.
inline constexpr uint32_t RESET_CORE          = 0x1;
inline constexpr uint32_t RESET_CONFIGURATION = 0x2;

// Pause classes are the priorities 0 to 7 and global pause as class 8.
inline constexpr uint32_t PAUSE_CLASSES = 9;
// The per lane counters hold room for the lanes of every supported MAC, the MAC register names the lanes in use.
inline constexpr uint32_t MAX_PCS_LANES = 20;
inline constexpr uint32_t MAX_FEC_LANES = 4;

// Counter words of interface version 1 in the order the kernel presents them.
// The words of the kernel clock come first, then those of the MAC transmit clock and of the MAC receive clock,
// every group starts with its 64 bit counters as low and high word, the later kernel clock counters follow at the end.
enum CounterWord : uint32_t {
    TX_FRAMES = 0,
    TX_FRAMES_HI,
    RX_FRAMES,
    RX_FRAMES_HI,
    TX_STALL_CYCLES,
    TX_STALL_CYCLES_HI,
    TX_FIFO_MAX,
    TX_PACKETS,
    TX_PACKETS_HI,
    TX_GOOD_PACKETS,
    TX_GOOD_PACKETS_HI,
    TX_BYTES,
    TX_BYTES_HI,
    TX_GOOD_BYTES,
    TX_GOOD_BYTES_HI,
    TX_MAC_FRAMES,
    TX_MAC_FRAMES_HI,
    TX_UNICAST,
    TX_UNICAST_HI,
    TX_MULTICAST,
    TX_MULTICAST_HI,
    TX_BROADCAST,
    TX_BROADCAST_HI,
    TX_VLAN,
    TX_VLAN_HI,
    TX_PAUSED_CYCLES,
    TX_PAUSED_CYCLES_HI,
    TX_PAUSE_FRAMES,
    TX_USER_PAUSE,
    TX_PAUSE_CLASS,
    TX_BAD_FCS = TX_PAUSE_CLASS + PAUSE_CLASSES,
    TX_FRAME_ERROR,
    TX_SMALL,
    TX_LARGE,
    TX_UNDERFLOW,
    TX_OVERFLOW,
    TX_LOCAL_FAULT_EVENTS,
    TX_PAUSED_COUNT,
    PAUSE_REQUEST_COUNT,
    RX_PACKETS,
    RX_PACKETS_HI,
    RX_GOOD_PACKETS,
    RX_GOOD_PACKETS_HI,
    RX_BYTES,
    RX_BYTES_HI,
    RX_GOOD_BYTES,
    RX_GOOD_BYTES_HI,
    RX_UNICAST,
    RX_UNICAST_HI,
    RX_MULTICAST,
    RX_MULTICAST_HI,
    RX_BROADCAST,
    RX_BROADCAST_HI,
    RX_VLAN,
    RX_VLAN_HI,
    RX_DROPPED_FRAMES,
    RX_DROPPED_FRAMES_HI,
    RX_FILTERED_FRAMES,
    RX_FILTERED_FRAMES_HI,
    RSFEC_CODEWORDS,
    RSFEC_CODEWORDS_HI,
    RSFEC_CORRECTED,
    RSFEC_CORRECTED_HI,
    RSFEC_SYMBOL_ERRORS,
    RX_BAD_FCS = RSFEC_SYMBOL_ERRORS + 2 * MAX_FEC_LANES,
    RX_STOMPED_FCS,
    RX_PACKET_BAD_FCS,
    RX_UNDERSIZE,
    RX_FRAGMENT,
    RX_OVERSIZE,
    RX_TOOLONG,
    RX_JABBER,
    RX_SMALL,
    RX_LARGE,
    RX_TRUNCATED,
    RX_BAD_CODE,
    RX_BAD_PREAMBLE,
    RX_BAD_SFD,
    RX_INRANGE_ERR,
    RX_CUT_FRAMES,
    RX_PAUSE_FRAMES,
    RX_USER_PAUSE,
    RX_PAUSE_XOFF,
    RX_PAUSE_XON = RX_PAUSE_XOFF + PAUSE_CLASSES,
    RX_ALIGNED_LOST = RX_PAUSE_XON + PAUSE_CLASSES,
    RX_STATUS_LOST,
    RX_BLOCK_LOCK_LOST,
    RX_SYNCED_ERR_EVENTS,
    RX_ALIGNED_ERR_EVENTS,
    RX_MISALIGNED_EVENTS,
    RX_HI_BER_EVENTS,
    RX_LOCAL_FAULT_EVENTS,
    RX_REMOTE_FAULT_EVENTS,
    RX_RECEIVED_LOCAL_FAULT_EVENTS,
    RX_INTERNAL_LOCAL_FAULT_EVENTS,
    RX_MF_ERR_EVENTS,
    RX_MF_LEN_ERR_EVENTS,
    RX_MF_REPEAT_ERR_EVENTS,
    RSFEC_HI_SER_EVENTS,
    RSFEC_UNCORRECTED,
    RX_BIP_ERRORS,
    RX_FRAMING_ERRORS = RX_BIP_ERRORS + MAX_PCS_LANES,
    RX_FIFO_MAX = RX_FRAMING_ERRORS + MAX_PCS_LANES,
    PAUSE_INFLIGHT_MAX,
    // The last received pause time of every class, two classes per word with the lower class in the low half.
    RX_PAUSE_QUANTA,
    // The PCS lane number of every received lane, six lanes of five bits per word.
    RX_PCS_LANES = RX_PAUSE_QUANTA + (PAUSE_CLASSES + 1) / 2,
    TX_OVERSIZE_FRAMES = RX_PCS_LANES + (MAX_PCS_LANES + 5) / 6,
    RX_MARKED_FRAMES,
    TX_FOREIGN_SOURCE_FRAMES,
    COUNTER_WORDS
};

// The monitor of the kernel fixes the start of every clock group and the word count.
static_assert(TX_PACKETS == 7 && RX_PACKETS == 47 && RX_BAD_FCS == 79 && RX_FIFO_MAX == 171 && TX_OVERSIZE_FRAMES == 182 &&
                  COUNTER_WORDS == 185,
              "the counter words must follow the kernel monitor");

// The DRP command starts one access, bits 9:0 address an attribute of the CMAC and DRP_WRITE selects a write.
// The status carries the data of the last read in bits 15:0 and DRP_BUSY while an access runs.
inline constexpr uint32_t DRP_WRITE = 0x00010000;
inline constexpr uint32_t DRP_BUSY  = 0x80000000;

// DRP addresses of the pause frame attributes of the CMAC from PG203, a 48 bit value takes three words, the low word first.
inline constexpr uint32_t ATTRIBUTE_TX_OPCODE_GPP    = 0x006;
inline constexpr uint32_t ATTRIBUTE_TX_ETHERTYPE_PPP = 0x007;
inline constexpr uint32_t ATTRIBUTE_TX_OPCODE_PPP    = 0x008;
inline constexpr uint32_t ATTRIBUTE_TX_SA_GPP        = 0x012;
inline constexpr uint32_t ATTRIBUTE_TX_DA_PPP        = 0x018;
inline constexpr uint32_t ATTRIBUTE_TX_SA_PPP        = 0x01e;

// Masks of the link status bits.
inline constexpr uint32_t RX_STATUS        = 0x00000001;
inline constexpr uint32_t RX_ALIGNED       = 0x00000002;
inline constexpr uint32_t RX_MISALIGNED    = 0x00000004;
inline constexpr uint32_t RX_ALIGNED_ERR   = 0x00000008;
inline constexpr uint32_t RX_HI_BER        = 0x00000010;
inline constexpr uint32_t RX_REMOTE_FAULT  = 0x00000020;
inline constexpr uint32_t RX_LOCAL_FAULT   = 0x00000040;
inline constexpr uint32_t RX_GOT_SIGNAL_OS = 0x00000080;
inline constexpr uint32_t TX_LOCAL_FAULT   = 0x00000100;
inline constexpr uint32_t RX_BLOCK_LOCK    = 0x00000200;
inline constexpr uint32_t RX_RESET_DONE    = 0x00000400;
inline constexpr uint32_t TX_RESET_DONE    = 0x00000800;
inline constexpr uint32_t GT_POWERGOOD     = 0x00001000;
inline constexpr uint32_t RX_ENABLED       = 0x00002000;
inline constexpr uint32_t TX_ENABLED       = 0x00004000;
inline constexpr uint32_t TX_PAUSED        = 0x00008000;
inline constexpr uint32_t PAUSE_REQUESTED  = 0x00010000;
inline constexpr uint32_t RX_PAUSE_REQUEST = 0x00020000;
inline constexpr uint32_t RX_RECEIVED_LOCAL_FAULT = 0x00040000;
inline constexpr uint32_t RX_INTERNAL_LOCAL_FAULT = 0x00080000;
inline constexpr uint32_t RSFEC_ALIGNED    = 0x00100000;
inline constexpr uint32_t RSFEC_AM_LOCK    = 0x00200000;
inline constexpr uint32_t RSFEC_HI_SER     = 0x00400000;

inline constexpr uint32_t LINK_UP    = RX_STATUS | RX_ALIGNED | TX_ENABLED;
inline constexpr uint32_t LINK_FAULT = RX_LOCAL_FAULT | RX_REMOTE_FAULT;

// Masks of the control bits, bit 0 is reserved.
inline constexpr uint32_t CONTROL_LOOPBACK    = 0x00000002;
inline constexpr uint32_t CONTROL_RX_PAUSE    = 0x00000004;
inline constexpr uint32_t CONTROL_TX_PAUSE    = 0x00000008;
inline constexpr uint32_t CONTROL_PAUSE_CLASS = 0x000000f0;
inline constexpr unsigned CONTROL_PAUSE_CLASS_SHIFT = 4;

// A pause class is global pause, or priority flow control on a priority from 0 to 7.
inline constexpr int PAUSE_GLOBAL = -1;
inline constexpr uint32_t PAUSE_CLASS_PFC = 0x8;

// Masks of the configuration bits.
inline constexpr uint32_t RX_FIFO_DEPTH_LOG2  = 0x0000007c;
inline constexpr uint32_t TX_FIFO_DEPTH_LOG2  = 0x00000f80;
inline constexpr uint32_t HW_EMU              = 0x00001000;
inline constexpr uint32_t PAUSE_CLASS_DEFAULT = 0x0001e000;
inline constexpr unsigned PAUSE_CLASS_DEFAULT_SHIFT = 13;
inline constexpr uint32_t FILTER_GROUPS       = 0x00fe0000;
inline constexpr unsigned FILTER_GROUPS_SHIFT = 17;
inline constexpr uint32_t FEC_DEFAULT         = 0x0f000000;
inline constexpr unsigned FEC_DEFAULT_SHIFT   = 24;

// Masks of the receive filter, an address is the 48 bit value with the first byte on the wire most significant.
inline constexpr uint32_t FILTER_ENABLE      = 0x00000001;
inline constexpr uint32_t FILTER_BROADCAST   = 0x00000002;
inline constexpr uint32_t FILTER_ALL_GROUPS  = 0x00000004;
inline constexpr uint32_t FILTER_GROUP_VALID = 0x80000000;
inline constexpr unsigned MAX_FILTER_GROUPS  = 64;
// The filter words mirror the registers from FILTER_ADDRESS on, the sw_emu kernel reads them from a buffer.
inline constexpr unsigned FILTER_WORDS       = (FILTER_GROUPS_ADDRESS - FILTER_ADDRESS) / 4 + 2 * MAX_FILTER_GROUPS;

// Masks of the FIFO status bits.
inline constexpr uint32_t FIFO_TX_PROG_EMPTY   = 0x00000001;
inline constexpr uint32_t FIFO_TX_ALMOST_EMPTY = 0x00000002;
inline constexpr uint32_t FIFO_TX_PROG_FULL    = 0x00000004;
inline constexpr uint32_t FIFO_TX_ALMOST_FULL  = 0x00000008;
inline constexpr uint32_t FIFO_RX_PROG_EMPTY   = 0x00000010;
inline constexpr uint32_t FIFO_RX_ALMOST_EMPTY = 0x00000020;
inline constexpr uint32_t FIFO_RX_PROG_FULL    = 0x00000040;
inline constexpr uint32_t FIFO_RX_ALMOST_FULL  = 0x00000080;

// The longest frame the 14 bit max frame register holds.
inline constexpr uint32_t MAX_FRAME_LIMIT = 16383;
inline constexpr uint32_t MIN_FRAME = 64;

inline int pause_priority_of_class(uint32_t pause_class)
{
    return (pause_class & PAUSE_CLASS_PFC) ? int(pause_class & 0x7) : PAUSE_GLOBAL;
}

inline uint32_t pause_class_of_priority(int priority)
{
    if (priority < PAUSE_GLOBAL || priority > 7) throw std::invalid_argument("pause priority must be global or 0 to 7");
    return priority == PAUSE_GLOBAL ? 0 : PAUSE_CLASS_PFC | uint32_t(priority);
}

// The MAC behind a kernel, every value comes from the MAC register.
enum class MacKind : uint32_t { unknown = 0, cmac_usplus = 1, dcmac = 2 };

// Forward error correction, RS(528,514) of IEEE 802.3 clause 91 or RS(544,514) of the PAM4 links.
enum class Fec : uint32_t { none = 0, rs528 = 1, rs544 = 2 };

inline std::string fec_name(Fec fec)
{
    switch (fec) {
    case Fec::none: return "none";
    case Fec::rs528: return "RS(528,514)";
    case Fec::rs544: return "RS(544,514)";
    }
    return "unknown";
}

struct MacInfo {
    MacKind kind = MacKind::unknown;
    uint32_t line_rate_gbps = 0;
    uint32_t stream_bytes = 0;
    // Bit n is set when the MAC supports the FEC mode with value n.
    uint32_t fec_modes = 0;
    uint32_t pcs_lanes = 0;
    uint32_t fec_lanes = 0;
    uint32_t counter_words = 0;

    MacInfo() = default;
    MacInfo(uint32_t mac, uint32_t layout)
        : kind(MacKind(mac & 0xf)), line_rate_gbps((mac >> 4) & 0xfff), stream_bytes((mac >> 16) & 0xff),
          fec_modes(mac >> 24), pcs_lanes(layout & 0xff), fec_lanes((layout >> 8) & 0xff), counter_words(layout >> 16) {}

    bool supports(Fec fec) const { return (fec_modes >> uint32_t(fec)) & 1; }

    std::string name() const
    {
        switch (kind) {
        case MacKind::cmac_usplus: return "UltraScale+ CMAC";
        case MacKind::dcmac: return "Versal DCMAC";
        default: return "unknown MAC";
        }
    }
};

// The build parameters of the kernel and the reset defaults of its settings.
struct BuildConfiguration {
    uint32_t rx_fifo_depth = 0;
    uint32_t tx_fifo_depth = 0;
    uint32_t rx_fifo_pause_threshold = 0;
    uint32_t rx_fifo_release_threshold = 0;
    uint32_t filter_groups = 0;
    Fec fec_default = Fec::none;
    int pause_priority_default = PAUSE_GLOBAL;
    bool hw_emu = false;

    BuildConfiguration() = default;
    BuildConfiguration(uint32_t configuration, uint32_t thresholds)
        : rx_fifo_depth(depth((configuration & RX_FIFO_DEPTH_LOG2) >> 2)),
          tx_fifo_depth(depth((configuration & TX_FIFO_DEPTH_LOG2) >> 7)),
          rx_fifo_pause_threshold(thresholds >> 16), rx_fifo_release_threshold(thresholds & 0xffff),
          filter_groups((configuration & FILTER_GROUPS) >> FILTER_GROUPS_SHIFT),
          fec_default(Fec((configuration & FEC_DEFAULT) >> FEC_DEFAULT_SHIFT)),
          pause_priority_default(pause_priority_of_class((configuration & PAUSE_CLASS_DEFAULT) >> PAUSE_CLASS_DEFAULT_SHIFT)),
          hw_emu(configuration & HW_EMU) {}

private:
    // The sw_emu kernel has no FIFOs, its depth fields are zero.
    static uint32_t depth(uint32_t log2) { return log2 ? 1u << log2 : 0; }
};

// The link state, the portable predicates first, the status bits of the MAC after them.
struct LinkStatus {
    uint32_t raw = 0;
    uint32_t rx_status = 0;
    uint32_t rx_aligned = 0;
    uint32_t rx_misaligned = 0;
    uint32_t rx_aligned_err = 0;
    uint32_t rx_hi_ber = 0;
    uint32_t rx_remote_fault = 0;
    uint32_t rx_local_fault = 0;
    uint32_t rx_got_signal_os = 0;
    uint32_t tx_local_fault = 0;
    uint32_t rx_block_lock = 0;
    uint32_t rx_reset_done = 0;
    uint32_t tx_reset_done = 0;
    uint32_t gt_powergood = 0;
    uint32_t rx_enabled = 0;
    uint32_t tx_enabled = 0;
    uint32_t tx_paused = 0;
    uint32_t pause_requested = 0;
    uint32_t rx_pause_request = 0;
    uint32_t rx_received_local_fault = 0;
    uint32_t rx_internal_local_fault = 0;
    uint32_t rsfec_aligned = 0;
    uint32_t rsfec_am_lock = 0;
    uint32_t rsfec_hi_ser = 0;

    explicit LinkStatus(uint32_t value = 0)
        : raw(value), rx_status(bit(value, RX_STATUS)), rx_aligned(bit(value, RX_ALIGNED)),
          rx_misaligned(bit(value, RX_MISALIGNED)), rx_aligned_err(bit(value, RX_ALIGNED_ERR)),
          rx_hi_ber(bit(value, RX_HI_BER)), rx_remote_fault(bit(value, RX_REMOTE_FAULT)),
          rx_local_fault(bit(value, RX_LOCAL_FAULT)), rx_got_signal_os(bit(value, RX_GOT_SIGNAL_OS)),
          tx_local_fault(bit(value, TX_LOCAL_FAULT)), rx_block_lock(bit(value, RX_BLOCK_LOCK)),
          rx_reset_done(bit(value, RX_RESET_DONE)), tx_reset_done(bit(value, TX_RESET_DONE)),
          gt_powergood(bit(value, GT_POWERGOOD)), rx_enabled(bit(value, RX_ENABLED)),
          tx_enabled(bit(value, TX_ENABLED)), tx_paused(bit(value, TX_PAUSED)),
          pause_requested(bit(value, PAUSE_REQUESTED)), rx_pause_request(bit(value, RX_PAUSE_REQUEST)),
          rx_received_local_fault(bit(value, RX_RECEIVED_LOCAL_FAULT)),
          rx_internal_local_fault(bit(value, RX_INTERNAL_LOCAL_FAULT)), rsfec_aligned(bit(value, RSFEC_ALIGNED)),
          rsfec_am_lock(bit(value, RSFEC_AM_LOCK)), rsfec_hi_ser(bit(value, RSFEC_HI_SER)) {}

    // The receiver is aligned and the transmitter enabled.
    bool up() const { return (raw & LINK_UP) == LINK_UP; }
    // The link carries frames in both directions without a fault.
    bool clean() const { return up() && (raw & LINK_FAULT) == 0; }
    bool fault() const { return (raw & LINK_FAULT) != 0; }
    bool paused() const { return (raw & TX_PAUSED) != 0; }

private:
    static uint32_t bit(uint32_t value, uint32_t mask) { return (value & mask) ? 1u : 0u; }
};

struct FifoStatus {
    bool tx_prog_empty = false;
    bool tx_almost_empty = false;
    bool tx_prog_full = false;
    bool tx_almost_full = false;
    bool rx_prog_empty = false;
    bool rx_almost_empty = false;
    bool rx_prog_full = false;
    bool rx_almost_full = false;

    explicit FifoStatus(uint32_t value = 0)
        : tx_prog_empty(value & FIFO_TX_PROG_EMPTY), tx_almost_empty(value & FIFO_TX_ALMOST_EMPTY),
          tx_prog_full(value & FIFO_TX_PROG_FULL), tx_almost_full(value & FIFO_TX_ALMOST_FULL),
          rx_prog_empty(value & FIFO_RX_PROG_EMPTY), rx_almost_empty(value & FIFO_RX_ALMOST_EMPTY),
          rx_prog_full(value & FIFO_RX_PROG_FULL), rx_almost_full(value & FIFO_RX_ALMOST_FULL) {}
};

// Counts since the last counter reset, the struct stays plain data so applications can copy and gather it as bytes.
// The frame counters of the kernel count at its streams, the MAC counters at the MAC, a link event counts every change
// of a link status into its bad state, the per lane counters hold the lanes the MAC register names.
struct Counters {
    // Kernel streams.
    uint64_t tx_frames = 0;
    uint64_t rx_frames = 0;
    // Cycles in which the transmit stream offered a beat that the kernel did not take.
    uint64_t tx_stall_cycles = 0;
    uint32_t tx_fifo_max = 0;
    // Frames the length guard ended at the transmit limit, they left with the error mark.
    uint32_t tx_oversize_frames = 0;
    // Frames that reached the receive stream with the error mark.
    uint32_t rx_marked_frames = 0;
    // Transmitted frames whose source is not the own address, counted while an own address is set.
    uint32_t tx_foreign_source_frames = 0;

    // MAC transmit.
    uint64_t tx_packets = 0;
    uint64_t tx_good_packets = 0;
    uint64_t tx_bytes = 0;
    uint64_t tx_good_bytes = 0;
    // Frames the TX FIFO handed to the MAC.
    uint64_t tx_mac_frames = 0;
    uint64_t tx_unicast = 0;
    uint64_t tx_multicast = 0;
    uint64_t tx_broadcast = 0;
    uint64_t tx_vlan = 0;
    uint64_t tx_paused_cycles = 0;
    uint32_t tx_pause_frames = 0;
    uint32_t tx_user_pause = 0;
    uint32_t tx_pause_class[PAUSE_CLASSES] = {};
    uint32_t tx_bad_fcs = 0;
    uint32_t tx_frame_error = 0;
    uint32_t tx_small = 0;
    uint32_t tx_large = 0;
    // The MAC transmitter ran out of data inside a frame or got more than it could take.
    uint32_t tx_underflow = 0;
    uint32_t tx_overflow = 0;
    uint32_t tx_local_fault_events = 0;
    uint32_t tx_paused_count = 0;
    uint32_t pause_request_count = 0;

    // MAC receive.
    uint64_t rx_packets = 0;
    uint64_t rx_good_packets = 0;
    uint64_t rx_bytes = 0;
    uint64_t rx_good_bytes = 0;
    uint64_t rx_unicast = 0;
    uint64_t rx_multicast = 0;
    uint64_t rx_broadcast = 0;
    uint64_t rx_vlan = 0;
    // Frames the RX FIFO had no room for, none of their beats reached the receive stream.
    uint64_t rx_dropped_frames = 0;
    uint64_t rx_filtered_frames = 0;
    uint32_t rx_bad_fcs = 0;
    uint32_t rx_stomped_fcs = 0;
    uint32_t rx_packet_bad_fcs = 0;
    uint32_t rx_undersize = 0;
    uint32_t rx_fragment = 0;
    uint32_t rx_oversize = 0;
    uint32_t rx_toolong = 0;
    uint32_t rx_jabber = 0;
    uint32_t rx_small = 0;
    uint32_t rx_large = 0;
    uint32_t rx_truncated = 0;
    uint32_t rx_bad_code = 0;
    uint32_t rx_bad_preamble = 0;
    uint32_t rx_bad_sfd = 0;
    uint32_t rx_inrange_err = 0;
    // Frames the RX FIFO ran out of room for after part of them entered, they end with a marked one byte zero beat.
    uint32_t rx_cut_frames = 0;
    uint32_t rx_pause_frames = 0;
    uint32_t rx_user_pause = 0;
    // Received pause frames per class with a pause time and with zero time, which releases the pause.
    uint32_t rx_pause_xoff[PAUSE_CLASSES] = {};
    uint32_t rx_pause_xon[PAUSE_CLASSES] = {};
    uint16_t rx_pause_quanta[PAUSE_CLASSES] = {};
    uint32_t rx_fifo_max = 0;
    uint32_t pause_inflight_max = 0;

    // Link events.
    uint32_t rx_aligned_lost = 0;
    uint32_t rx_status_lost = 0;
    uint32_t rx_block_lock_lost = 0;
    uint32_t rx_synced_err_events = 0;
    uint32_t rx_aligned_err_events = 0;
    uint32_t rx_misaligned_events = 0;
    uint32_t rx_hi_ber_events = 0;
    uint32_t rx_local_fault_events = 0;
    uint32_t rx_remote_fault_events = 0;
    uint32_t rx_received_local_fault_events = 0;
    uint32_t rx_internal_local_fault_events = 0;
    uint32_t rx_mf_err_events = 0;
    uint32_t rx_mf_len_err_events = 0;
    uint32_t rx_mf_repeat_err_events = 0;
    uint32_t rsfec_hi_ser_events = 0;

    // Line quality per lane, BIP-8 and sync header errors show bit errors of the line without FEC, even while it is idle.
    uint32_t pcs_lanes = 0;
    uint32_t fec_lanes = 0;
    uint64_t rsfec_codewords = 0;
    uint64_t rsfec_corrected = 0;
    uint32_t rsfec_uncorrected = 0;
    uint64_t rsfec_symbol_errors[MAX_FEC_LANES] = {};
    uint32_t rx_bip_errors[MAX_PCS_LANES] = {};
    uint32_t rx_framing_errors[MAX_PCS_LANES] = {};
    // The PCS lane number every received lane carries.
    uint8_t rx_pcs_lane[MAX_PCS_LANES] = {};

    // Received frames damaged on the link or cut short, with a bad or stomped FCS, a fragment, cut at the maximum
    // length of the MAC or cut at the RX FIFO, they reach the receive stream with the error mark.
    uint64_t frames_with_errors() const
    {
        return uint64_t(rx_bad_fcs) + rx_stomped_fcs + rx_fragment + rx_toolong + rx_cut_frames;
    }

    uint64_t bip_errors() const { return sum(rx_bip_errors, pcs_lanes); }

    uint64_t framing_errors() const { return sum(rx_framing_errors, pcs_lanes); }

    // Changes of the link into a bad state in either direction, zero while the link stayed up.
    uint64_t link_events() const
    {
        return uint64_t(rx_aligned_lost) + rx_status_lost + rx_block_lock_lost + rx_synced_err_events +
               rx_aligned_err_events + rx_misaligned_events + rx_hi_ber_events + rx_local_fault_events +
               rx_remote_fault_events + rx_received_local_fault_events + rx_internal_local_fault_events +
               rx_mf_err_events + rx_mf_len_err_events + rx_mf_repeat_err_events + rsfec_hi_ser_events +
               tx_local_fault_events;
    }

    // Everything that cost or damaged a frame since the counter reset, an empty list means a healthy port.
    std::vector<std::string> problems() const
    {
        std::vector<std::string> found;
        auto check = [&found](uint64_t count, const char *name) {
            if (count) found.push_back(std::to_string(count) + " " + name);
        };
        check(frames_with_errors(), "received frames with errors");
        check(rx_marked_frames, "received frames with the error mark");
        check(rx_dropped_frames, "received frames dropped at the RX FIFO");
        check(tx_oversize_frames, "transmitted frames cut at the length limit");
        check(tx_foreign_source_frames, "transmitted frames whose source is not the own address");
        check(tx_underflow, "transmit underflows");
        check(tx_overflow, "transmit overflows");
        check(rsfec_uncorrected, "uncorrected codewords");
        check(link_events(), "link events");
        return found;
    }

    bool healthy() const { return problems().empty(); }

private:
    template <typename T> static uint64_t sum(const T *values, uint32_t count)
    {
        uint64_t total = 0;
        for (uint32_t i = 0; i < count; i++) total += values[i];
        return total;
    }
};

// Access to the 32 bit registers of one kernel, the backend decides how the words travel.
class Registers {
public:
    virtual ~Registers() = default;
    virtual uint32_t read(uint32_t address) = 0;
    virtual void write(uint32_t address, uint32_t value) = 0;
    // An emulated MAC that runs as a kernel of its own ends with these, a hardware MAC never ends.
    virtual void request_shutdown() {}
    virtual void wait_for_shutdown() {}
};

// A shared MAC owns its native register aperture for the lifetime of its port bindings.
// Operations on ports sharing this core must be serialized by the caller.
class MacCore {
public:
    MacCore(MacKind kind, uint32_t index, std::unique_ptr<Registers> registers)
        : kind_(kind), index_(index), registers_(std::move(registers))
    {
        if (kind != MacKind::cmac_usplus && kind != MacKind::dcmac)
            throw std::invalid_argument("the MAC core kind is unsupported");
        if (!registers_) throw std::invalid_argument("the MAC core needs native registers");
    }

    MacCore(const MacCore &) = delete;
    MacCore &operator=(const MacCore &) = delete;
    MacCore(MacCore &&) = delete;
    MacCore &operator=(MacCore &&) = delete;

    MacKind kind() const { return kind_; }
    uint32_t index() const { return index_; }
    Registers &registers() { return *registers_; }

private:
    MacKind kind_;
    uint32_t index_;
    std::unique_ptr<Registers> registers_;
};

// A native port number is independent of the physical connector number.
// Bindings retain the shared core and never reset it when a port is released.
class MacPort {
public:
    MacPort(std::shared_ptr<MacCore> core, uint32_t native_port)
        : core_(std::move(core)), native_port_(native_port)
    {
        if (!core_) throw std::invalid_argument("the MAC port needs a shared core");
        const uint32_t ports = core_->kind() == MacKind::dcmac ? 6 : 1;
        if (native_port >= ports) throw std::invalid_argument("the native MAC port is out of range");
    }

    const std::shared_ptr<MacCore> &core() const { return core_; }
    uint32_t native_port() const { return native_port_; }

    // Register version two encodes the DCMAC index above the native port byte.
    static MacPort from_backend_info(std::shared_ptr<MacCore> core, uint32_t backend_info)
    {
        if (!core || core->kind() != MacKind::dcmac || core->index() != (backend_info >> 8))
            throw std::invalid_argument("the backend information names a different DCMAC core");
        return MacPort(std::move(core), backend_info & 0xff);
    }

private:
    std::shared_ptr<MacCore> core_;
    uint32_t native_port_;
};

#ifndef ETHERNET_FLOW_NO_XRT
// The registers of a compute unit in hw and hw_emu.
class XrtRegisters : public Registers {
public:
    explicit XrtRegisters(xrt::ip ip) : ip_(std::move(ip)) {}
    XrtRegisters(const xrt::device &device, const xrt::uuid &xclbin_uuid, const std::string &compute_unit)
        : ip_(device, xclbin_uuid, compute_unit) {}

    uint32_t read(uint32_t address) override { return ip_.read_register(address); }
    void write(uint32_t address, uint32_t value) override { ip_.write_register(address, value); }

private:
    xrt::ip ip_;
};

// The registers of a port in sw_emu, the object runs the pipe kernel that replaces the MAC and emulates the register map.
// The filter registers and the length limit reach the pipe kernel through its buffers, the counters read as zero,
// the link is up while both pipes of the port exist, and the CMAC attributes live in a memory of the object.
class SwEmuRegisters : public Registers {
public:
    SwEmuRegisters(const xrt::device &device, const xrt::uuid &xclbin_uuid, uint32_t port) : port_(port)
    {
        rank = rank_of_process();
        pipe_kernel = xrt::kernel(device, xclbin_uuid, kernel_name(port));
        control_bo = xrt::bo(device, CONTROL_WORDS * sizeof(uint32_t), pipe_kernel.group_id(3));
        configuration_bo = xrt::bo(device, sizeof(uint32_t), pipe_kernel.group_id(4));
        filter_bo = xrt::bo(device, FILTER_WORDS * sizeof(uint32_t), pipe_kernel.group_id(5));
        sync_control();
        uint32_t zero = 0;
        configuration_bo.write(&zero);
        configuration_bo.sync(XCL_BO_SYNC_BO_TO_DEVICE);
        filter.assign(FILTER_WORDS, 0);
        sync_filter();

        pipe_run = xrt::run(pipe_kernel);
        pipe_run.set_arg(2, port);
        pipe_run.set_arg(3, control_bo);
        pipe_run.set_arg(4, configuration_bo);
        pipe_run.set_arg(5, filter_bo);
        pipe_run.start();
        read_defaults();
        reset_configuration();
    }

    ~SwEmuRegisters() override
    {
        request_shutdown();
        wait_for_shutdown();
    }

    static std::string kernel_name(uint32_t port)
    {
        return "ethernet_flow_sw_emu:{ethernet_flow_sw_emu_" + std::to_string(port) + "}";
    }

    // The pipes of a port belong to the rank of its process, MPI launchers name it, ETHERNET_FLOW_RANK names it otherwise.
    static int rank_of_process()
    {
        const char *value = std::getenv("OMPI_COMM_WORLD_RANK");
        if (!value) value = std::getenv("PMIX_RANK");
        if (!value) value = std::getenv("ETHERNET_FLOW_RANK");
        return value ? std::atoi(value) : 0;
    }

    uint32_t read(uint32_t address) override
    {
        switch (address) {
        case ID_ADDRESS: return KERNEL_ID;
        case VERSION_ADDRESS: return INTERFACE_VERSION;
        case MAC_INFO_ADDRESS: return MAC_INFO;
        case LAYOUT_ADDRESS: return LAYOUT;
        case CONFIGURATION_ADDRESS: return configuration;
        case FIFO_THRESHOLDS_ADDRESS: return 0;
        case FIFO_STATUS_ADDRESS: return 0;
        case LINK_STATUS_ADDRESS:
            return pipes_present() ? LINK_UP | RX_BLOCK_LOCK | RX_RESET_DONE | TX_RESET_DONE | GT_POWERGOOD | RX_ENABLED : 0;
        case DRP_STATUS_ADDRESS: return drp_read_data;
        default: break;
        }
        if (address >= COUNTERS_ADDRESS) return 0;
        if (is_filter(address)) return filter[(address - FILTER_ADDRESS) / 4];
        const auto word = words.find(address);
        return word == words.end() ? 0 : word->second;
    }

    void write(uint32_t address, uint32_t value) override
    {
        if (address == RESET_ADDRESS) {
            if (value & RESET_CONFIGURATION) reset_configuration();
            words[RESET_ADDRESS] = value & RESET_CORE;
        } else if (address == CONTROL_ADDRESS) {
            words[CONTROL_ADDRESS] = value & 0xfe;
        } else if (address == FEC_ADDRESS) {
            words[FEC_ADDRESS] = value & 0xf;
        } else if (address == MAX_FRAME_ADDRESS) {
            words[MAX_FRAME_ADDRESS] = value & MAX_FRAME_LIMIT;
            control[CONTROL_MAX_FRAME] = value & MAX_FRAME_LIMIT;
            sync_control();
        } else if (address == DRP_COMMAND_ADDRESS) {
            const uint32_t attribute = value & 0x3ff;
            if (value & DRP_WRITE) attributes[attribute] = uint16_t(words[DRP_WRITE_DATA_ADDRESS]);
            drp_read_data = attributes[attribute];
            words[DRP_COMMAND_ADDRESS] = value & (DRP_WRITE | 0x3ff);
        } else if (is_filter(address)) {
            filter[(address - FILTER_ADDRESS) / 4] = value;
            sync_filter();
        } else if (address < COUNTERS_ADDRESS) {
            words[address] = value;
        }
    }

    void request_shutdown() override
    {
        if (shutdown_requested) return;
        control[CONTROL_SHUTDOWN] = 1;
        sync_control();
        shutdown_requested = true;
    }

    void wait_for_shutdown() override
    {
        if (shutdown_requested && !shutdown_finished) {
            pipe_run.wait();
            shutdown_finished = true;
        }
    }

private:
    // The kernel reports the CMAC at 100 Gbit/s that it replaces.
    static constexpr uint32_t MAC_INFO = 0x03u << 24 | 64u << 16 | 100u << 4 | uint32_t(MacKind::cmac_usplus);
    static constexpr uint32_t LAYOUT = COUNTER_WORDS << 16 | MAX_FEC_LANES << 8 | MAX_PCS_LANES;
    static constexpr uint32_t CONFIGURATION_READY = 0x80000000;
    static constexpr uint32_t CONTROL_WORDS = 2;
    static constexpr uint32_t CONTROL_SHUTDOWN = 0;
    static constexpr uint32_t CONTROL_MAX_FRAME = 1;

    uint32_t port_ = 0;
    int rank = 0;
    xrt::kernel pipe_kernel;
    xrt::run pipe_run;
    xrt::bo control_bo;
    xrt::bo configuration_bo;
    xrt::bo filter_bo;
    uint32_t control[CONTROL_WORDS] = {};
    std::vector<uint32_t> filter;
    uint32_t configuration = 0;
    uint32_t filter_default = 0;
    uint32_t max_frame_default = 0;
    std::map<uint32_t, uint32_t> words;
    std::map<uint32_t, uint16_t> attributes;
    uint32_t drp_read_data = 0;
    bool shutdown_requested = false;
    bool shutdown_finished = false;

    static bool is_filter(uint32_t address)
    {
        return address >= FILTER_ADDRESS && address < FILTER_ADDRESS + 4 * FILTER_WORDS;
    }

    void sync_control()
    {
        control_bo.write(control);
        control_bo.sync(XCL_BO_SYNC_BO_TO_DEVICE);
    }

    void sync_filter()
    {
        filter_bo.write(filter.data());
        filter_bo.sync(XCL_BO_SYNC_BO_TO_DEVICE);
    }

    bool pipes_present() const
    {
        const char *pipe_dir = std::getenv("ETHERNET_FLOW_PIPE_DIR");
        if (!pipe_dir) return false;
        const std::string path = std::string(pipe_dir) + "/rank" + std::to_string(rank) + "/link_i" + std::to_string(port_) + "_";
        for (const char *pipe : {"tx", "rx"}) {
            struct stat info;
            if (stat((path + pipe).c_str(), &info) != 0 || !S_ISFIFO(info.st_mode)) return false;
        }
        return true;
    }

    // The pipe kernel publishes its build parameters, its filter default and its length limit as soon as it runs.
    void read_defaults()
    {
        const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(3);
        do {
            uint32_t word = 0;
            configuration_bo.sync(XCL_BO_SYNC_BO_FROM_DEVICE);
            configuration_bo.read(&word);
            if (word & CONFIGURATION_READY) {
                configuration = word & ~CONFIGURATION_READY;
                filter_bo.sync(XCL_BO_SYNC_BO_FROM_DEVICE);
                filter_bo.read(filter.data());
                filter_default = filter[0];
                control_bo.sync(XCL_BO_SYNC_BO_FROM_DEVICE);
                control_bo.read(control);
                max_frame_default = control[CONTROL_MAX_FRAME];
                return;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(1));
        } while (std::chrono::steady_clock::now() < deadline);
        request_shutdown();
        throw std::runtime_error("timed out waiting for the sw_emu configuration");
    }

    // The same defaults the register block of the kernel applies, the attributes as the CMAC is built.
    void reset_configuration()
    {
        const uint32_t pause_class = (configuration & PAUSE_CLASS_DEFAULT) >> PAUSE_CLASS_DEFAULT_SHIFT;
        words[CONTROL_ADDRESS] = pause_class << CONTROL_PAUSE_CLASS_SHIFT | CONTROL_RX_PAUSE | CONTROL_TX_PAUSE;
        words[PAUSE_TIMING_ADDRESS] = 0x7fffffff;
        words[FEC_ADDRESS] = (configuration & FEC_DEFAULT) >> FEC_DEFAULT_SHIFT;
        words[MAX_FRAME_ADDRESS] = max_frame_default;
        words[COUNTER_RESET_ADDRESS] = 0;
        words[DRP_RESET_ADDRESS] = 0;
        filter.assign(FILTER_WORDS, 0);
        filter[0] = filter_default;
        sync_filter();
        control[CONTROL_MAX_FRAME] = max_frame_default;
        sync_control();
        const uint64_t source = 0x0200000000feull | uint64_t(port_) << 8;
        const uint64_t pause_destination = 0x0180c2000001ull;
        attributes.clear();
        attributes[ATTRIBUTE_TX_OPCODE_GPP] = 0x0001;
        attributes[ATTRIBUTE_TX_ETHERTYPE_PPP] = 0x8808;
        attributes[ATTRIBUTE_TX_OPCODE_PPP] = 0x0101;
        for (uint32_t word = 0; word < 3; word++) {
            attributes[ATTRIBUTE_TX_SA_GPP + word] = uint16_t(source >> (16 * word));
            attributes[ATTRIBUTE_TX_SA_PPP + word] = uint16_t(source >> (16 * word));
            attributes[ATTRIBUTE_TX_DA_PPP + word] = uint16_t(pause_destination >> (16 * word));
        }
    }
};

#endif

// Settings that configure() applies in the order the MAC needs, an unset optional keeps the build default.
struct Settings {
    // The own unicast address, also the source of the pause frames, zero leaves the receive filter without one.
    uint64_t address = 0;
    std::vector<uint64_t> groups;
    bool broadcast = true;
    bool all_groups = false;
    bool filter = true;
    std::optional<Fec> fec;
    // PAUSE_GLOBAL or a priority from 0 to 7.
    std::optional<int> pause_priority;
    bool rx_pause = true;
    bool tx_pause = true;
    std::optional<uint32_t> max_frame;
    bool loopback = false;
};

// One port of the kernel.
// Every method works the same in hw, hw_emu and sw_emu, the register backend hides the difference.
// Methods of one object must not run concurrently.
// Calls sharing a MAC core must be serialized, including calls on different ports.
class EthernetFlow {
public:
#ifndef ETHERNET_FLOW_NO_XRT
    // hw and hw_emu open the compute unit ethernet_flow_<port>, sw_emu starts the pipe kernel of the port.
    EthernetFlow(uint32_t port, const xrt::device &device, const xrt::uuid &xclbin_uuid)
        : EthernetFlow(open(port, device, xclbin_uuid), port) {}
#endif

    // Any register access, for example a compute unit with another name or a platform without XRT.
    EthernetFlow(std::unique_ptr<Registers> registers, uint32_t port) : registers_(std::move(registers)), port_(port)
    {
        if (!registers_) throw std::invalid_argument("the EthernetFlow port needs registers");
        identify();
    }

    // The common registers belong to this physical port, native registers belong to the shared MAC.
    EthernetFlow(std::unique_ptr<Registers> registers, uint32_t port, MacPort mac_port)
        : EthernetFlow(std::move(registers), port)
    {
        if (!mac_port.core() || mac_port.core()->kind() != mac_.kind)
            throw std::invalid_argument("the port and shared core have different MAC kinds");
        mac_port_ = std::move(mac_port);
    }

    EthernetFlow(const EthernetFlow &) = delete;
    EthernetFlow &operator=(const EthernetFlow &) = delete;
    EthernetFlow(EthernetFlow &&) noexcept = default;
    EthernetFlow &operator=(EthernetFlow &&other) noexcept
    {
        if (this == &other) return *this;
        shutdown();
        registers_ = std::move(other.registers_);
        mac_port_ = std::move(other.mac_port_);
        port_ = other.port_;
        mac_ = other.mac_;
        build_ = other.build_;
        attribute_map_checked = other.attribute_map_checked;
        return *this;
    }

    ~EthernetFlow() { shutdown(); }

    static std::string compute_unit(uint32_t port)
    {
        const std::string kernel = "ethernet_flow_" + std::to_string(port);
        return kernel + ":{" + kernel + "}";
    }

    static bool sw_emu()
    {
        const char *mode = std::getenv("XCL_EMULATION_MODE");
        return mode && std::string(mode) == "sw_emu";
    }

    // Identification

    uint32_t port() const { return port_; }
    const MacInfo &mac() const { return mac_; }
    const BuildConfiguration &build() const { return build_; }
    const std::optional<MacPort> &mac_port() const { return mac_port_; }

    // Setup

    // Every setting returns to its build default, then the core and the counters reset, so a new application never
    // inherits the address, the groups or the flow control of the previous one, the link comes up again afterwards.
    void reset_configuration()
    {
        write(RESET_ADDRESS, RESET_CONFIGURATION | RESET_CORE);
        write(RESET_ADDRESS, 0);
        attribute_map_checked = false;
        reset_counters();
    }

    // Applies all settings in the order the MAC needs, the FEC and the loopback take effect with one core reset,
    // the own address becomes the pause source afterwards, the receive filter opens last.
    // Wait for the link afterwards, frames sent before it is up are lost.
    void configure(const Settings &settings)
    {
        reset_configuration();
        if (settings.fec) write_fec(*settings.fec);
        set_control(CONTROL_LOOPBACK, settings.loopback);
        set_control(CONTROL_RX_PAUSE, settings.rx_pause);
        set_control(CONTROL_TX_PAUSE, settings.tx_pause);
        if (settings.pause_priority) set_pause_priority(*settings.pause_priority);
        if (settings.max_frame) set_max_frame(*settings.max_frame);
        reset_core();
        set_address(settings.address);
        set_broadcast(settings.broadcast);
        set_all_groups(settings.all_groups);
        for (uint64_t group : settings.groups) join_group(group);
        set_filter(settings.filter);
        reset_counters();
    }

    // The partner may still signal a remote fault after the receiver aligned and fault bits can stick until read,
    // so the link counts as up once two reads half a second apart are clean.
    bool wait_for_link(uint32_t timeout_ms)
    {
        bool clean = false;
        for (uint32_t waited = 0; waited <= timeout_ms; waited += 500) {
            const bool previous = clean;
            clean = link().clean();
            if (clean && previous) return true;
            std::this_thread::sleep_for(std::chrono::milliseconds(500));
        }
        return false;
    }

    // The core reset drops the frames in both FIFOs, so it belongs to times without traffic.
    void reset_core()
    {
        write(RESET_ADDRESS, RESET_CORE);
        write(RESET_ADDRESS, 0);
    }

    void reset_counters()
    {
        write(COUNTER_RESET_ADDRESS, 1);
        write(COUNTER_RESET_ADDRESS, 0);
    }

    // Link and MAC

    LinkStatus link() { return LinkStatus(read(LINK_STATUS_ADDRESS)); }

    Fec fec() { return Fec(read(FEC_ADDRESS) & 0xf); }

    // The MAC takes the FEC mode with a core reset, so the link drops and has to come up again.
    void set_fec(Fec fec)
    {
        write_fec(fec);
        reset_core();
    }

    bool loopback() { return read(CONTROL_ADDRESS) & CONTROL_LOOPBACK; }

    // Every frame returns inside the transceiver of the port, nothing reaches the link partner.
    // The transceiver takes the loopback with a core reset.
    void set_loopback(bool enable)
    {
        set_control(CONTROL_LOOPBACK, enable);
        reset_core();
    }

    // The longest transmitted frame in bytes without the frame check sequence.
    // A longer frame ends at the limit with the error mark, so every receiver discards or marks it.
    uint32_t max_frame() { return read(MAX_FRAME_ADDRESS) & MAX_FRAME_LIMIT; }

    void set_max_frame(uint32_t bytes)
    {
        if (bytes < MIN_FRAME || bytes > MAX_FRAME_LIMIT)
            throw std::invalid_argument("the frame limit must be " + std::to_string(MIN_FRAME) + " to " + std::to_string(MAX_FRAME_LIMIT) + " bytes");
        write(MAX_FRAME_ADDRESS, bytes);
    }

    // Flow control

    bool rx_pause_enabled() { return read(CONTROL_ADDRESS) & CONTROL_RX_PAUSE; }

    // A received pause frame stops the transmitter between frames.
    void set_rx_pause(bool enable) { set_control(CONTROL_RX_PAUSE, enable); }

    bool tx_pause_enabled() { return read(CONTROL_ADDRESS) & CONTROL_TX_PAUSE; }

    // The RX FIFO thresholds request pause frames from the link partner.
    void set_tx_pause(bool enable) { set_control(CONTROL_TX_PAUSE, enable); }

    // PAUSE_GLOBAL for global pause, otherwise the priority of priority flow control.
    int pause_priority() { return pause_priority_of_class((read(CONTROL_ADDRESS) & CONTROL_PAUSE_CLASS) >> CONTROL_PAUSE_CLASS_SHIFT); }

    // The class of sent and honored pause frames, a switch with priority flow control needs its lossless priority.
    // In global mode every received class stops the transmitter, with a priority only that priority and global pause.
    // The kernel applies a new class between two pause requests.
    void set_pause_priority(int priority)
    {
        const uint32_t pause_class = pause_class_of_priority(priority);
        write(CONTROL_ADDRESS, (read(CONTROL_ADDRESS) & ~CONTROL_PAUSE_CLASS) | (pause_class << CONTROL_PAUSE_CLASS_SHIFT));
    }

    static std::string pause_name(int priority)
    {
        return priority == PAUSE_GLOBAL ? "global" : "priority " + std::to_string(priority);
    }

    uint16_t pause_quanta() { return read(PAUSE_TIMING_ADDRESS) & 0xffff; }

    uint16_t pause_refresh() { return read(PAUSE_TIMING_ADDRESS) >> 16; }

    // A pause frame asks for quanta times 512 bit times and is repeated after refresh quanta.
    void set_pause_timing(uint16_t quanta, uint16_t refresh) { write(PAUSE_TIMING_ADDRESS, (uint32_t(refresh) << 16) | quanta); }

    // Source address of the global and priority pause frames the MAC sends.
    uint64_t pause_source()
    {
        require_cmac("the pause source");
        return read_cmac_attribute48(ATTRIBUTE_TX_SA_PPP);
    }

    // The MAC takes the new source in its reset, so the link comes up again afterwards.
    void set_pause_source(uint64_t mac)
    {
        if (mac == 0 || mac >> 48 || (mac >> 40) & 1)
            throw std::invalid_argument("the pause source must be a nonzero 48 bit unicast address");
        require_cmac("the pause source");
        check_attribute_map();
        write(DRP_RESET_ADDRESS, 1);
        for (uint32_t attribute : {ATTRIBUTE_TX_SA_GPP, ATTRIBUTE_TX_SA_PPP})
            for (uint32_t word = 0; word < 3; word++) set_cmac_attribute(attribute + word, uint16_t(mac >> (16 * word)));
        write(DRP_RESET_ADDRESS, 0);
        if (read_cmac_attribute48(ATTRIBUTE_TX_SA_GPP) != mac || read_cmac_attribute48(ATTRIBUTE_TX_SA_PPP) != mac)
            throw std::runtime_error("the MAC did not take the pause source address");
    }

    // Receive address filter
    // An enabled filter drops every frame before the RX FIFO whose destination is not the own address, broadcast
    // while accepted, a group while all groups are accepted, or a joined group, a disabled filter passes every frame.
    // A change applies from the next frame on.

    bool filter_enabled() { return read(FILTER_ADDRESS) & FILTER_ENABLE; }

    void set_filter(bool enable) { set_filter_bit(FILTER_ENABLE, enable); }

    bool broadcast_accepted() { return read(FILTER_ADDRESS) & FILTER_BROADCAST; }

    void set_broadcast(bool accept) { set_filter_bit(FILTER_BROADCAST, accept); }

    bool all_groups_accepted() { return read(FILTER_ADDRESS) & FILTER_ALL_GROUPS; }

    void set_all_groups(bool accept) { set_filter_bit(FILTER_ALL_GROUPS, accept); }

    // The own unicast address, zero leaves it unset.
    uint64_t address() { return read_address(FILTER_OWN_ADDRESS) & 0xffffffffffffull; }

    // A nonzero address also becomes the source of the pause frames, which restarts the link, so it precedes the link wait.
    void set_address(uint64_t mac)
    {
        if (mac >> 48 || (mac >> 40) & 1) throw std::invalid_argument("the own address must be a 48 bit unicast address");
        write_address(FILTER_OWN_ADDRESS, mac, false);
        if (mac != 0 && mac_.kind == MacKind::cmac_usplus && pause_source() != mac) set_pause_source(mac);
    }

    std::vector<uint64_t> groups()
    {
        std::vector<uint64_t> joined;
        for (unsigned i = 0; i < build_.filter_groups; i++) {
            const uint64_t entry = read_address(group_address(i));
            if (entry >> 63) joined.push_back(entry & 0xffffffffffffull);
        }
        return joined;
    }

    // A group occupies one entry of the table, joining a joined group changes nothing.
    void join_group(uint64_t mac)
    {
        if (mac >> 48 || !((mac >> 40) & 1)) throw std::invalid_argument("a group address needs the group bit");
        unsigned free_entry = build_.filter_groups;
        for (unsigned i = 0; i < build_.filter_groups; i++) {
            const uint64_t entry = read_address(group_address(i));
            if ((entry >> 63) && (entry & 0xffffffffffffull) == mac) return;
            if (!(entry >> 63) && free_entry == build_.filter_groups) free_entry = i;
        }
        if (free_entry == build_.filter_groups) throw std::runtime_error("the group table of the receive filter is full");
        write_address(group_address(free_entry), mac, true);
    }

    void leave_group(uint64_t mac)
    {
        for (unsigned i = 0; i < build_.filter_groups; i++) {
            const uint64_t entry = read_address(group_address(i));
            if ((entry >> 63) && (entry & 0xffffffffffffull) == mac) write(group_address(i) + 4, uint32_t(mac >> 32) & 0xffff);
        }
    }

    // Monitoring

    FifoStatus fifo_status() { return FifoStatus(read(FIFO_STATUS_ADDRESS)); }

    uint32_t counter(CounterWord word) { return read(COUNTERS_ADDRESS + 4 * word); }

    // The high word is read twice, so a carry between the two reads does not combine two values.
    uint64_t counter64(CounterWord low)
    {
        const CounterWord high = CounterWord(low + 1);
        const uint32_t high_before = counter(high);
        uint32_t low_value = counter(low);
        const uint32_t high_after = counter(high);
        if (high_before != high_after) low_value = counter(low);
        return (uint64_t(high_after) << 32) | low_value;
    }

    Counters counters()
    {
        Counters c;
        c.tx_frames = counter64(TX_FRAMES);
        c.rx_frames = counter64(RX_FRAMES);
        c.tx_stall_cycles = counter64(TX_STALL_CYCLES);
        c.tx_fifo_max = counter(TX_FIFO_MAX);
        c.tx_oversize_frames = counter(TX_OVERSIZE_FRAMES);
        c.rx_marked_frames = counter(RX_MARKED_FRAMES);
        c.tx_foreign_source_frames = counter(TX_FOREIGN_SOURCE_FRAMES);

        c.tx_packets = counter64(TX_PACKETS);
        c.tx_good_packets = counter64(TX_GOOD_PACKETS);
        c.tx_bytes = counter64(TX_BYTES);
        c.tx_good_bytes = counter64(TX_GOOD_BYTES);
        c.tx_mac_frames = counter64(TX_MAC_FRAMES);
        c.tx_unicast = counter64(TX_UNICAST);
        c.tx_multicast = counter64(TX_MULTICAST);
        c.tx_broadcast = counter64(TX_BROADCAST);
        c.tx_vlan = counter64(TX_VLAN);
        c.tx_paused_cycles = counter64(TX_PAUSED_CYCLES);
        c.tx_pause_frames = counter(TX_PAUSE_FRAMES);
        c.tx_user_pause = counter(TX_USER_PAUSE);
        for (uint32_t i = 0; i < PAUSE_CLASSES; i++) c.tx_pause_class[i] = counter(CounterWord(TX_PAUSE_CLASS + i));
        c.tx_bad_fcs = counter(TX_BAD_FCS);
        c.tx_frame_error = counter(TX_FRAME_ERROR);
        c.tx_small = counter(TX_SMALL);
        c.tx_large = counter(TX_LARGE);
        c.tx_underflow = counter(TX_UNDERFLOW);
        c.tx_overflow = counter(TX_OVERFLOW);
        c.tx_local_fault_events = counter(TX_LOCAL_FAULT_EVENTS);
        c.tx_paused_count = counter(TX_PAUSED_COUNT);
        c.pause_request_count = counter(PAUSE_REQUEST_COUNT);

        c.rx_packets = counter64(RX_PACKETS);
        c.rx_good_packets = counter64(RX_GOOD_PACKETS);
        c.rx_bytes = counter64(RX_BYTES);
        c.rx_good_bytes = counter64(RX_GOOD_BYTES);
        c.rx_unicast = counter64(RX_UNICAST);
        c.rx_multicast = counter64(RX_MULTICAST);
        c.rx_broadcast = counter64(RX_BROADCAST);
        c.rx_vlan = counter64(RX_VLAN);
        c.rx_dropped_frames = counter64(RX_DROPPED_FRAMES);
        c.rx_filtered_frames = counter64(RX_FILTERED_FRAMES);
        c.rx_bad_fcs = counter(RX_BAD_FCS);
        c.rx_stomped_fcs = counter(RX_STOMPED_FCS);
        c.rx_packet_bad_fcs = counter(RX_PACKET_BAD_FCS);
        c.rx_undersize = counter(RX_UNDERSIZE);
        c.rx_fragment = counter(RX_FRAGMENT);
        c.rx_oversize = counter(RX_OVERSIZE);
        c.rx_toolong = counter(RX_TOOLONG);
        c.rx_jabber = counter(RX_JABBER);
        c.rx_small = counter(RX_SMALL);
        c.rx_large = counter(RX_LARGE);
        c.rx_truncated = counter(RX_TRUNCATED);
        c.rx_bad_code = counter(RX_BAD_CODE);
        c.rx_bad_preamble = counter(RX_BAD_PREAMBLE);
        c.rx_bad_sfd = counter(RX_BAD_SFD);
        c.rx_inrange_err = counter(RX_INRANGE_ERR);
        c.rx_cut_frames = counter(RX_CUT_FRAMES);
        c.rx_pause_frames = counter(RX_PAUSE_FRAMES);
        c.rx_user_pause = counter(RX_USER_PAUSE);
        for (uint32_t i = 0; i < PAUSE_CLASSES; i++) {
            c.rx_pause_xoff[i] = counter(CounterWord(RX_PAUSE_XOFF + i));
            c.rx_pause_xon[i] = counter(CounterWord(RX_PAUSE_XON + i));
            c.rx_pause_quanta[i] = uint16_t(counter(CounterWord(RX_PAUSE_QUANTA + i / 2)) >> (16 * (i % 2)));
        }
        c.rx_fifo_max = counter(RX_FIFO_MAX);
        c.pause_inflight_max = counter(PAUSE_INFLIGHT_MAX);

        c.rx_aligned_lost = counter(RX_ALIGNED_LOST);
        c.rx_status_lost = counter(RX_STATUS_LOST);
        c.rx_block_lock_lost = counter(RX_BLOCK_LOCK_LOST);
        c.rx_synced_err_events = counter(RX_SYNCED_ERR_EVENTS);
        c.rx_aligned_err_events = counter(RX_ALIGNED_ERR_EVENTS);
        c.rx_misaligned_events = counter(RX_MISALIGNED_EVENTS);
        c.rx_hi_ber_events = counter(RX_HI_BER_EVENTS);
        c.rx_local_fault_events = counter(RX_LOCAL_FAULT_EVENTS);
        c.rx_remote_fault_events = counter(RX_REMOTE_FAULT_EVENTS);
        c.rx_received_local_fault_events = counter(RX_RECEIVED_LOCAL_FAULT_EVENTS);
        c.rx_internal_local_fault_events = counter(RX_INTERNAL_LOCAL_FAULT_EVENTS);
        c.rx_mf_err_events = counter(RX_MF_ERR_EVENTS);
        c.rx_mf_len_err_events = counter(RX_MF_LEN_ERR_EVENTS);
        c.rx_mf_repeat_err_events = counter(RX_MF_REPEAT_ERR_EVENTS);
        c.rsfec_hi_ser_events = counter(RSFEC_HI_SER_EVENTS);

        c.pcs_lanes = std::min(mac_.pcs_lanes, MAX_PCS_LANES);
        c.fec_lanes = std::min(mac_.fec_lanes, MAX_FEC_LANES);
        c.rsfec_codewords = counter64(RSFEC_CODEWORDS);
        c.rsfec_corrected = counter64(RSFEC_CORRECTED);
        c.rsfec_uncorrected = counter(RSFEC_UNCORRECTED);
        for (uint32_t i = 0; i < c.fec_lanes; i++) c.rsfec_symbol_errors[i] = counter64(CounterWord(RSFEC_SYMBOL_ERRORS + 2 * i));
        for (uint32_t i = 0; i < c.pcs_lanes; i++) {
            c.rx_bip_errors[i] = counter(CounterWord(RX_BIP_ERRORS + i));
            c.rx_framing_errors[i] = counter(CounterWord(RX_FRAMING_ERRORS + i));
            c.rx_pcs_lane[i] = uint8_t((counter(CounterWord(RX_PCS_LANES + i / 6)) >> (5 * (i % 6))) & 0x1f);
        }
        return c;
    }

    void print_configuration(std::ostream &out = std::cout) const
    {
        out << "EthernetFlow port " << port_ << ", " << mac_.name() << " at " << mac_.line_rate_gbps << " Gbit/s, "
            << 8 * mac_.stream_bytes << " bit streams" << (build_.hw_emu ? ", hardware emulation" : "") << std::endl;
        out << "RX FIFO " << build_.rx_fifo_depth << " beats with pause at "
            << build_.rx_fifo_pause_threshold << " and release at " << build_.rx_fifo_release_threshold << ", TX FIFO "
            << build_.tx_fifo_depth << " beats, " << build_.filter_groups << " filter groups" << std::endl;
        out << "defaults: FEC " << fec_name(build_.fec_default) << ", pause " << pause_name(build_.pause_priority_default) << std::endl;
    }

    void print_link_status(std::ostream &out = std::cout)
    {
        const LinkStatus status = link();
        out << "link " << (status.clean() ? "up" : status.up() ? "up with a fault" : "down") << ", RX aligned "
            << status.rx_aligned << ", block lock " << status.rx_block_lock << ", high bit error rate " << status.rx_hi_ber
            << ", local fault " << status.rx_local_fault << ", remote fault " << status.rx_remote_fault
            << ", TX local fault " << status.tx_local_fault << ", GT power good " << status.gt_powergood
            << ", TX paused " << status.tx_paused << ", pause requested " << status.pause_requested << std::endl;
    }

    void print_counters(std::ostream &out = std::cout)
    {
        const Counters c = counters();
        out << "TX frames: " << c.tx_frames << ", to the MAC " << c.tx_mac_frames << ", cut at the limit "
            << c.tx_oversize_frames << ", foreign source " << c.tx_foreign_source_frames << ", stalled cycles " << c.tx_stall_cycles << ", FIFO maximum " << c.tx_fifo_max
            << " beats" << std::endl;
        out << "RX frames: " << c.rx_frames << ", marked " << c.rx_marked_frames << ", dropped " << c.rx_dropped_frames
            << ", cut " << c.rx_cut_frames << ", filtered " << c.rx_filtered_frames << ", FIFO maximum " << c.rx_fifo_max
            << " beats" << std::endl;
        out << "TX packets: " << c.tx_packets << " good " << c.tx_good_packets << " bytes " << c.tx_bytes << " bad FCS "
            << c.tx_bad_fcs << " underflow " << c.tx_underflow << " overflow " << c.tx_overflow << std::endl;
        out << "RX packets: " << c.rx_packets << " good " << c.rx_good_packets << " bytes " << c.rx_bytes
            << " with errors " << c.frames_with_errors() << std::endl;
        out << "line: BIP-8 errors " << c.bip_errors() << " sync header errors " << c.framing_errors()
            << ", FEC codewords " << c.rsfec_codewords << " corrected " << c.rsfec_corrected << " uncorrected "
            << c.rsfec_uncorrected << ", link events " << c.link_events() << std::endl;
        out << "pause frames: received " << c.rx_pause_frames + c.rx_user_pause << " sent "
            << c.tx_pause_frames + c.tx_user_pause << ", transmitter paused " << c.tx_paused_count << " times, "
            << c.tx_paused_cycles << " cycles, requests " << c.pause_request_count << ", in flight maximum "
            << c.pause_inflight_max << " beats" << std::endl;
        for (const std::string &problem : c.problems()) out << "problem: " << problem << std::endl;
    }

    // Attributes of the UltraScale+ CMAC through its dynamic reconfiguration port, addresses as in the DRP map of PG203.
    // PG203 lists CTL_TX_DA_PPP wrongly, the simulation model puts it at 0x18 to 0x1a.
    uint16_t cmac_attribute(uint32_t attribute)
    {
        require_cmac("a CMAC attribute");
        return drp_access(attribute, false, 0);
    }

    // PG203 asks for the DRP reset while an attribute changes.
    void set_cmac_attribute(uint32_t attribute, uint16_t value)
    {
        require_cmac("a CMAC attribute");
        drp_access(attribute, true, value);
    }

    // Emulation

    // An emulated MAC that runs as a kernel ends with the object, several ports ask first and wait afterwards.
    void request_shutdown()
    {
        if (registers_) registers_->request_shutdown();
    }

    void wait_for_shutdown()
    {
        if (registers_) registers_->wait_for_shutdown();
    }

    void shutdown()
    {
        request_shutdown();
        wait_for_shutdown();
    }

private:
    std::optional<MacPort> mac_port_;
    std::unique_ptr<Registers> registers_;
    uint32_t port_ = 0;
    MacInfo mac_;
    BuildConfiguration build_;
    bool attribute_map_checked = false;

#ifndef ETHERNET_FLOW_NO_XRT
    static std::unique_ptr<Registers> open(uint32_t port, const xrt::device &device, const xrt::uuid &xclbin_uuid)
    {
        if (sw_emu()) return std::make_unique<SwEmuRegisters>(device, xclbin_uuid, port);
        return std::make_unique<XrtRegisters>(device, xclbin_uuid, compute_unit(port));
    }
#endif

    uint32_t read(uint32_t address) { return registers_->read(address); }

    void write(uint32_t address, uint32_t value) { registers_->write(address, value); }

    // A kernel of another interface version has another register map or counter layout, so nothing else is read.
    void identify()
    {
        const uint32_t id = read(ID_ADDRESS);
        const uint32_t version = read(VERSION_ADDRESS);
        if (id != KERNEL_ID)
            throw std::runtime_error("port " + std::to_string(port_) + " is no EthernetFlow kernel of interface version " +
                                     std::to_string(INTERFACE_VERSION) + " or newer");
        if (version != INTERFACE_VERSION)
            throw std::runtime_error("the EthernetFlow kernel of port " + std::to_string(port_) + " has interface version " +
                                     std::to_string(version) + ", this header supports version " + std::to_string(INTERFACE_VERSION));
        mac_ = MacInfo(read(MAC_INFO_ADDRESS), read(LAYOUT_ADDRESS));
        if (mac_.counter_words != COUNTER_WORDS || mac_.pcs_lanes > MAX_PCS_LANES || mac_.fec_lanes > MAX_FEC_LANES)
            throw std::runtime_error("the counter layout of the EthernetFlow kernel does not match its interface version");
        build_ = BuildConfiguration(read(CONFIGURATION_ADDRESS), read(FIFO_THRESHOLDS_ADDRESS));
    }

    void write_fec(Fec fec)
    {
        if (!mac_.supports(fec)) throw std::invalid_argument("the " + mac_.name() + " does not support FEC " + fec_name(fec));
        write(FEC_ADDRESS, uint32_t(fec));
    }

    void set_control(uint32_t mask, bool enable)
    {
        const uint32_t control = read(CONTROL_ADDRESS);
        write(CONTROL_ADDRESS, enable ? (control | mask) : (control & ~mask));
    }

    void require_cmac(const char *what) const
    {
        if (mac_.kind != MacKind::cmac_usplus) throw std::logic_error(std::string(what) + " needs the UltraScale+ CMAC");
    }

    uint16_t drp_access(uint32_t attribute, bool write_access, uint16_t value)
    {
        if (write_access) write(DRP_WRITE_DATA_ADDRESS, value);
        write(DRP_COMMAND_ADDRESS, (write_access ? DRP_WRITE : 0) | (attribute & 0x3ff));
        // An access takes microseconds on hardware, the deadline only bounds a MAC that never answers.
        const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(30);
        uint32_t status = read(DRP_STATUS_ADDRESS);
        while (status & DRP_BUSY) {
            if (std::chrono::steady_clock::now() > deadline) throw std::runtime_error("the DRP of the MAC does not answer");
            status = read(DRP_STATUS_ADDRESS);
        }
        return uint16_t(status);
    }

    uint64_t read_cmac_attribute48(uint32_t attribute)
    {
        uint64_t value = 0;
        for (uint32_t word = 0; word < 3; word++) value |= uint64_t(drp_access(attribute + word, false, 0)) << (16 * word);
        return value;
    }

    // The fields next to the source addresses hold known values, a mismatch means the address map is wrong
    // and no attribute gets written.
    void check_attribute_map()
    {
        if (attribute_map_checked) return;
        if (drp_access(ATTRIBUTE_TX_OPCODE_GPP, false, 0) != 0x0001 || drp_access(ATTRIBUTE_TX_ETHERTYPE_PPP, false, 0) != 0x8808 ||
            drp_access(ATTRIBUTE_TX_OPCODE_PPP, false, 0) != 0x0101)
            throw std::runtime_error("the DRP attributes of the MAC do not match the expected map");
        attribute_map_checked = true;
    }

    static uint32_t group_address(unsigned entry) { return FILTER_GROUPS_ADDRESS + 8 * entry; }

    void set_filter_bit(uint32_t mask, bool enable)
    {
        const uint32_t control = read(FILTER_ADDRESS);
        write(FILTER_ADDRESS, enable ? (control | mask) : (control & ~mask));
    }

    // Bit 63 of the result carries the valid bit of a group entry.
    uint64_t read_address(uint32_t address)
    {
        const uint64_t high = read(address + 4);
        return (high & 0x80000000u) << 32 | (high & 0xffffu) << 32 | read(address);
    }

    // The low word goes first, so a free group entry turns valid only with its complete address.
    void write_address(uint32_t address, uint64_t mac, bool valid)
    {
        write(address, uint32_t(mac));
        write(address + 4, (uint32_t(mac >> 32) & 0xffffu) | (valid ? FILTER_GROUP_VALID : 0));
    }
};

} // namespace ethernet_flow
