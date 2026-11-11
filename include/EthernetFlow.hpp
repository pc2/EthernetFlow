/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */

#pragma once

#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <iostream>
#include <stdexcept>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include <sys/stat.h>
#include <unistd.h>

#include <experimental/xrt_ip.h>
#include <xrt/xrt_bo.h>
#include <xrt/xrt_device.h>
#include <xrt/xrt_kernel.h>

namespace ethernet_flow {

// control s axi addresses
static const uint32_t CORE_RESET_ADDRESS      = 0x00000010;
static const uint32_t COUNTER_RESET_ADDRESS   = 0x00000014;
static const uint32_t CONFIGURATION_ADDRESS   = 0x00000018;
static const uint32_t FIFO_THRESHOLDS_ADDRESS = 0x0000001c;
static const uint32_t LINK_STATUS_ADDRESS     = 0x00000020;
static const uint32_t CONTROL_ADDRESS         = 0x00000024;
static const uint32_t PAUSE_TIMING_ADDRESS    = 0x00000028;
static const uint32_t FIFO_STATUS_ADDRESS     = 0x0000002c;
static const uint32_t COUNTERS_ADDRESS        = 0x00000030;
static const uint32_t FILTER_ADDRESS          = 0x00000100;
static const uint32_t FILTER_OWN_ADDRESS      = 0x00000104;
static const uint32_t FILTER_GROUPS_ADDRESS   = 0x00000110;

// counter words in the order the kernel presents them, 64 bit counters take a low and a high word
enum CounterWord : uint32_t {
    TX_FRAMES = 0,
    RX_FRAMES,
    RX_DROPPED_FRAMES,
    TX_PAUSED_COUNT,
    TX_PAUSED_CYCLES,
    PAUSE_REQUEST_COUNT,
    PAUSE_INFLIGHT_MAX,
    RX_PAUSE_FRAMES,
    TX_PAUSE_FRAMES,
    RX_PACKETS,
    RX_PACKETS_HI,
    RX_GOOD_PACKETS,
    RX_GOOD_PACKETS_HI,
    RX_BYTES,
    RX_BYTES_HI,
    RX_GOOD_BYTES,
    RX_GOOD_BYTES_HI,
    RX_BAD_FCS,
    RX_STOMPED_FCS,
    RX_UNDERSIZE,
    RX_FRAGMENT,
    RX_OVERSIZE,
    RX_TOOLONG,
    RX_JABBER,
    RX_SMALL,
    RX_LARGE,
    RX_USER_PAUSE,
    RX_BAD_CODE,
    TX_PACKETS,
    TX_PACKETS_HI,
    TX_GOOD_PACKETS,
    TX_GOOD_PACKETS_HI,
    TX_BYTES,
    TX_BYTES_HI,
    TX_GOOD_BYTES,
    TX_GOOD_BYTES_HI,
    TX_BAD_FCS,
    TX_USER_PAUSE,
    TX_FRAME_ERROR,
    RX_FILTERED_FRAMES,
    COUNTER_WORDS
};

// masks for link status bits
static const uint32_t RX_STATUS        = 0x00000001;
static const uint32_t RX_ALIGNED       = 0x00000002;
static const uint32_t RX_MISALIGNED    = 0x00000004;
static const uint32_t RX_ALIGNED_ERR   = 0x00000008;
static const uint32_t RX_HI_BER        = 0x00000010;
static const uint32_t RX_REMOTE_FAULT  = 0x00000020;
static const uint32_t RX_LOCAL_FAULT   = 0x00000040;
static const uint32_t RX_GOT_SIGNAL_OS = 0x00000080;
static const uint32_t TX_LOCAL_FAULT   = 0x00000100;
static const uint32_t RX_BLOCK_LOCK    = 0x00000200;
static const uint32_t RX_RESET_DONE    = 0x00000400;
static const uint32_t TX_RESET_DONE    = 0x00000800;
static const uint32_t GT_POWERGOOD     = 0x00001000;
static const uint32_t RX_ENABLED       = 0x00002000;
static const uint32_t TX_ENABLED       = 0x00004000;
static const uint32_t TX_PAUSED        = 0x00008000;
static const uint32_t PAUSE_REQUESTED  = 0x00010000;
static const uint32_t RX_PAUSE_REQUEST = 0x00020000;

static const uint32_t LINK_UP    = RX_STATUS | RX_ALIGNED | TX_ENABLED;
static const uint32_t LINK_FAULT = RX_LOCAL_FAULT | RX_REMOTE_FAULT;

// masks for control bits
static const uint32_t CONTROL_RS_FEC   = 0x00000001;
static const uint32_t CONTROL_LOOPBACK = 0x00000002;
static const uint32_t CONTROL_RX_PAUSE = 0x00000004;
static const uint32_t CONTROL_TX_PAUSE = 0x00000008;
static const uint32_t CONTROL_PAUSE_CLASS = 0x000000f0;
static const unsigned CONTROL_PAUSE_CLASS_SHIFT = 4;

// A pause class is global pause, or priority flow control on a priority from 0 to 7.
static const int PAUSE_GLOBAL = -1;
static const uint32_t PAUSE_CLASS_PFC = 0x8;

// masks for configuration bits
static const uint32_t PADDING_MODE       = 0x00000003;
static const uint32_t RX_FIFO_DEPTH_LOG2 = 0x0000007c;
static const uint32_t TX_FIFO_DEPTH_LOG2 = 0x00000f80;
static const uint32_t RS_FEC_DEFAULT     = 0x00001000;
static const uint32_t HW_EMU             = 0x00002000;
static const uint32_t PAUSE_CLASS_DEFAULT = 0x0003c000;
static const unsigned PAUSE_CLASS_DEFAULT_SHIFT = 14;
static const uint32_t FILTER_GROUPS          = 0x01fc0000;
static const unsigned FILTER_GROUPS_SHIFT    = 18;

// masks for the receive filter, an address is the 48 bit value with the first byte on the wire most significant
static const uint32_t FILTER_ENABLE      = 0x00000001;
static const uint32_t FILTER_BROADCAST   = 0x00000002;
static const uint32_t FILTER_ALL_GROUPS  = 0x00000004;
static const uint32_t FILTER_GROUP_VALID = 0x80000000;
static const unsigned MAX_FILTER_GROUPS  = 64;
// The filter words mirror the registers from FILTER_ADDRESS on, the sw_emu kernel reads them from a buffer.
static const unsigned FILTER_WORDS       = (FILTER_GROUPS_ADDRESS - FILTER_ADDRESS) / 4 + 2 * MAX_FILTER_GROUPS;

inline int pause_priority_of_class(uint32_t pause_class)
{
    return (pause_class & PAUSE_CLASS_PFC) ? int(pause_class & 0x7) : PAUSE_GLOBAL;
}

// the sw_emu kernel reports its configuration through a buffer
static const uint32_t SW_EMU_CONFIGURATION_READY = 0x80000000;

// masks for fifo status bits
static const uint32_t FIFO_TX_PROG_EMPTY   = 0x00000001;
static const uint32_t FIFO_TX_ALMOST_EMPTY = 0x00000002;
static const uint32_t FIFO_TX_PROG_FULL    = 0x00000004;
static const uint32_t FIFO_TX_ALMOST_FULL  = 0x00000008;
static const uint32_t FIFO_RX_PROG_EMPTY   = 0x00000010;
static const uint32_t FIFO_RX_ALMOST_EMPTY = 0x00000020;
static const uint32_t FIFO_RX_PROG_FULL    = 0x00000040;
static const uint32_t FIFO_RX_ALMOST_FULL  = 0x00000080;
static const char *fifo_status_name[8] = {
    "FIFO tx prog empty",
    "FIFO tx almost empty",
    "FIFO tx prog full",
    "FIFO tx almost full",
    "FIFO rx prog empty",
    "FIFO rx almost empty",
    "FIFO rx prog full",
    "FIFO rx almost full",
};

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

    explicit LinkStatus(uint32_t value = 0)
        : raw(value), rx_status(bit(value, RX_STATUS)), rx_aligned(bit(value, RX_ALIGNED)),
          rx_misaligned(bit(value, RX_MISALIGNED)), rx_aligned_err(bit(value, RX_ALIGNED_ERR)),
          rx_hi_ber(bit(value, RX_HI_BER)), rx_remote_fault(bit(value, RX_REMOTE_FAULT)),
          rx_local_fault(bit(value, RX_LOCAL_FAULT)), rx_got_signal_os(bit(value, RX_GOT_SIGNAL_OS)),
          tx_local_fault(bit(value, TX_LOCAL_FAULT)), rx_block_lock(bit(value, RX_BLOCK_LOCK)),
          rx_reset_done(bit(value, RX_RESET_DONE)), tx_reset_done(bit(value, TX_RESET_DONE)),
          gt_powergood(bit(value, GT_POWERGOOD)), rx_enabled(bit(value, RX_ENABLED)),
          tx_enabled(bit(value, TX_ENABLED)), tx_paused(bit(value, TX_PAUSED)),
          pause_requested(bit(value, PAUSE_REQUESTED)), rx_pause_request(bit(value, RX_PAUSE_REQUEST)) {}

    // The link carries frames in both directions without a fault.
    bool clean() const { return (raw & LINK_UP) == LINK_UP && (raw & LINK_FAULT) == 0; }

private:
    static uint32_t bit(uint32_t value, uint32_t mask) { return (value & mask) ? 1u : 0u; }
};

// Counts since the last counter reset.
struct Counters {
    uint32_t tx_frames = 0;
    uint32_t rx_frames = 0;
    uint32_t rx_dropped_frames = 0;
    uint32_t tx_paused_count = 0;
    uint32_t tx_paused_cycles = 0;
    uint32_t pause_request_count = 0;
    uint32_t pause_inflight_max = 0;
    uint32_t rx_pause_frames = 0;
    uint32_t tx_pause_frames = 0;
    uint64_t rx_packets = 0;
    uint64_t rx_good_packets = 0;
    uint64_t rx_bytes = 0;
    uint64_t rx_good_bytes = 0;
    uint32_t rx_bad_fcs = 0;
    uint32_t rx_stomped_fcs = 0;
    uint32_t rx_undersize = 0;
    uint32_t rx_fragment = 0;
    uint32_t rx_oversize = 0;
    uint32_t rx_toolong = 0;
    uint32_t rx_jabber = 0;
    uint32_t rx_small = 0;
    uint32_t rx_large = 0;
    uint32_t rx_user_pause = 0;
    uint32_t rx_bad_code = 0;
    uint64_t tx_packets = 0;
    uint64_t tx_good_packets = 0;
    uint64_t tx_bytes = 0;
    uint64_t tx_good_bytes = 0;
    uint32_t tx_bad_fcs = 0;
    uint32_t tx_user_pause = 0;
    uint32_t tx_frame_error = 0;
    uint32_t rx_filtered_frames = 0;

    // Received frames the MAC flagged as damaged, with a bad or stomped FCS or cut at the maximum length.
    // They reach the receive stream without a mark, so frames received since the last counter reset are intact only while this stays zero.
    uint64_t frames_with_errors() const { return uint64_t(rx_bad_fcs) + rx_stomped_fcs + rx_toolong; }
};

// In hw and hw_emu the class talks to the kernel registers.
// In sw_emu it runs the pipe kernel that replaces the MAC and answers from its own state.
class EthernetFlow
{
public:
    EthernetFlow(xrt::ip ip) : ip(ip), is_emulation(false)
    {
        read_configuration();
    }

    EthernetFlow(std::string name, xrt::device &device, xrt::uuid &xclbin_uuid)
        : EthernetFlow(xrt::ip(device, xclbin_uuid, name)) {}

    EthernetFlow(uint32_t instance, xrt::device &device, xrt::uuid &xclbin_uuid)
    {
        const char *emu_mode = std::getenv("XCL_EMULATION_MODE");
        is_sw_emu = (emu_mode != nullptr && std::string(emu_mode) == "sw_emu");
        bool hw_emu_mode = (emu_mode != nullptr && std::string(emu_mode) == "hw_emu");
        is_emulation = is_sw_emu || hw_emu_mode;
        instance_id = instance;
        rank_id = rank();

        if (is_sw_emu) {
            pipe_kernel = xrt::kernel(device, xclbin_uuid, sw_emu_kernel_name(instance));

            control_bo = xrt::bo(device, sizeof(unsigned int), pipe_kernel.group_id(3));
            configuration_bo = xrt::bo(device, sizeof(unsigned int), pipe_kernel.group_id(4));
            filter_bo = xrt::bo(device, FILTER_WORDS * sizeof(unsigned int), pipe_kernel.group_id(5));
            unsigned int zero = 0;
            control_bo.write(&zero);
            control_bo.sync(XCL_BO_SYNC_BO_TO_DEVICE);
            configuration_bo.write(&zero);
            configuration_bo.sync(XCL_BO_SYNC_BO_TO_DEVICE);
            sw_emu_filter.assign(FILTER_WORDS, 0);
            filter_bo.write(sw_emu_filter.data());
            filter_bo.sync(XCL_BO_SYNC_BO_TO_DEVICE);

            pipe_run = xrt::run(pipe_kernel);
            pipe_run.set_arg(2, instance_id);
            pipe_run.set_arg(3, control_bo);
            pipe_run.set_arg(4, configuration_bo);
            pipe_run.set_arg(5, filter_bo);
            pipe_run.start();

            read_sw_emu_configuration();
        } else {
            ip = xrt::ip(device, xclbin_uuid, kernel_name(instance));
            read_configuration();
        }
    }

    EthernetFlow() : is_emulation(false) {}

    EthernetFlow(const EthernetFlow&) = delete;
    EthernetFlow& operator=(const EthernetFlow&) = delete;

    EthernetFlow(EthernetFlow&& other) noexcept { move_from(std::move(other)); }

    EthernetFlow& operator=(EthernetFlow&& other) noexcept
    {
        shutdown();
        move_from(std::move(other));
        return *this;
    }

    ~EthernetFlow() { shutdown(); }

    static std::string kernel_name(uint32_t instance)
    {
        const std::string kernel = "ethernet_flow_" + std::to_string(instance);
        return kernel + ":{" + kernel + "}";
    }

    static std::string sw_emu_kernel_name(uint32_t instance)
    {
        return "ethernet_flow_sw_emu:{ethernet_flow_sw_emu_" + std::to_string(instance) + "}";
    }

    static int rank()
    {
        const char *value = std::getenv("OMPI_COMM_WORLD_RANK");
        if (!value) value = std::getenv("PMIX_RANK");
        if (!value) value = std::getenv("ETHERNET_FLOW_RANK");
        return value ? std::atoi(value) : 0;
    }

    // Shutdown of the sw_emu pipe kernel, requested before any wait so several ports end together.

    void request_shutdown()
    {
        if (is_sw_emu) {
            if (sw_emu_shutdown_requested) return;
            unsigned int one = 1;
            control_bo.write(&one);
            control_bo.sync(XCL_BO_SYNC_BO_TO_DEVICE);
            sw_emu_shutdown_requested = true;
        } else if (is_emulation) {
            reset_core();
        }
    }

    void wait_for_shutdown()
    {
        if (is_sw_emu && sw_emu_shutdown_requested && !sw_emu_shutdown_finished) {
            pipe_run.wait();
            sw_emu_shutdown_finished = true;
        }
    }

    void shutdown()
    {
        request_shutdown();
        wait_for_shutdown();
    }

    // Configuration

    uint32_t get_configuration()
    {
        if (is_sw_emu) return sw_emu_configuration;
        return ip.read_register(CONFIGURATION_ADDRESS);
    }

    void print_configuration()
    {
        std::cout << "EthernetFlow configuration: " << std::endl;
        std::cout << "padding mode: " << (uint16_t)padding_mode << std::endl;
        std::cout << "RX FIFO depth: " << rx_fifo_depth << std::endl;
        std::cout << "TX FIFO depth: " << tx_fifo_depth << std::endl;
        std::cout << "RX FIFO pause request threshold: " << fifo_prog_full_threshold << std::endl;
        std::cout << "RX FIFO pause release threshold: " << fifo_prog_empty_threshold << std::endl;
        std::cout << "RS-FEC at reset: " << rs_fec_default << std::endl;
        std::cout << "pause at reset: " << pause_name(pause_priority_default) << std::endl;
        std::cout << "receive filter group entries: " << filter_groups << std::endl;
        std::cout << "hardware emulation: " << hw_emu << std::endl;
    }

    // Current link status

    // The sw_emu link is up while both pipes of the port exist, topomux lays them out before the host starts.
    uint32_t get_link_status()
    {
        if (is_sw_emu) {
            return pipes_present() ? LINK_UP | RX_BLOCK_LOCK | RX_RESET_DONE | TX_RESET_DONE | GT_POWERGOOD | RX_ENABLED : 0;
        }
        return ip.read_register(LINK_STATUS_ADDRESS);
    }

    bool pipes_present()
    {
        const char *pipe_dir = std::getenv("ETHERNET_FLOW_PIPE_DIR");
        if (!pipe_dir) return false;
        const std::string port = std::string(pipe_dir) + "/rank" + std::to_string(rank_id) + "/link_i" +
                                 std::to_string(instance_id) + "_";
        for (const char *pipe : {"tx", "rx"}) {
            struct stat info;
            if (stat((port + pipe).c_str(), &info) != 0 || !S_ISFIFO(info.st_mode)) return false;
        }
        return true;
    }

    LinkStatus link()
    {
        return LinkStatus(get_link_status());
    }

    bool link_clean()
    {
        return link().clean();
    }

    // The partner may still signal a remote fault after the receiver aligned and fault bits can
    // stick until read, so the link counts as up once two reads half a second apart are clean.
    bool wait_for_link(size_t timeout_ms)
    {
        bool clean = false;
        for (size_t waited = 0; waited <= timeout_ms; waited += 500) {
            const bool previous = clean;
            clean = link_clean();
            if (clean && previous) {
                return true;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(500));
        }
        return false;
    }

    void print_link_status()
    {
        LinkStatus status = link();
        std::cout << "RX status: " << status.rx_status << std::endl;
        std::cout << "RX aligned: " << status.rx_aligned << std::endl;
        std::cout << "RX block lock: " << status.rx_block_lock << std::endl;
        std::cout << "RX high bit error rate: " << status.rx_hi_ber << std::endl;
        std::cout << "RX local fault: " << status.rx_local_fault << std::endl;
        std::cout << "RX remote fault: " << status.rx_remote_fault << std::endl;
        std::cout << "TX local fault: " << status.tx_local_fault << std::endl;
        std::cout << "GT power good: " << status.gt_powergood << std::endl;
        std::cout << "RX enabled: " << status.rx_enabled << std::endl;
        std::cout << "TX enabled: " << status.tx_enabled << std::endl;
        std::cout << "TX paused: " << status.tx_paused << std::endl;
        std::cout << "pause requested: " << status.pause_requested << std::endl;
    }

    // Control

    uint32_t get_control()
    {
        if (is_sw_emu) return sw_emu_control;
        return ip.read_register(CONTROL_ADDRESS);
    }

    void set_control(uint32_t mask, bool enable)
    {
        uint32_t control = get_control();
        control = enable ? (control | mask) : (control & ~mask);
        if (is_sw_emu) {
            sw_emu_control = control;
        } else {
            ip.write_register(CONTROL_ADDRESS, control);
        }
    }

    bool rs_fec()
    {
        return get_control() & CONTROL_RS_FEC;
    }

    // RS-FEC changes with the MAC in reset, so the link drops and has to come up again.
    void set_rs_fec(bool enable)
    {
        set_control(CONTROL_RS_FEC, enable);
        reset_core();
    }

    bool loopback()
    {
        return get_control() & CONTROL_LOOPBACK;
    }

    void set_loopback(bool enable)
    {
        set_control(CONTROL_LOOPBACK, enable);
    }

    bool rx_pause_enabled()
    {
        return get_control() & CONTROL_RX_PAUSE;
    }

    // A received pause frame stops the transmitter between frames.
    void set_rx_pause(bool enable)
    {
        set_control(CONTROL_RX_PAUSE, enable);
    }

    bool tx_pause_enabled()
    {
        return get_control() & CONTROL_TX_PAUSE;
    }

    // The RX FIFO thresholds request pause frames from the link partner.
    void set_tx_pause(bool enable)
    {
        set_control(CONTROL_TX_PAUSE, enable);
    }

    // PAUSE_GLOBAL for global pause, otherwise the priority of priority flow control.
    int pause_priority()
    {
        return pause_priority_of_class((get_control() & CONTROL_PAUSE_CLASS) >> CONTROL_PAUSE_CLASS_SHIFT);
    }

    // The class of sent and honored pause frames, a switch with priority flow control needs its lossless priority.
    // In global mode every received class stops the transmitter, with a priority only that priority and global pause.
    // The kernel applies a new class between two pause requests.
    void set_pause_priority(int priority)
    {
        if (priority < PAUSE_GLOBAL || priority > 7) throw std::invalid_argument("pause priority must be global or 0 to 7");
        const uint32_t pause_class = priority == PAUSE_GLOBAL ? 0 : PAUSE_CLASS_PFC | uint32_t(priority);
        const uint32_t control = (get_control() & ~CONTROL_PAUSE_CLASS) | (pause_class << CONTROL_PAUSE_CLASS_SHIFT);
        if (is_sw_emu) {
            sw_emu_control = control;
        } else {
            ip.write_register(CONTROL_ADDRESS, control);
        }
    }

    static std::string pause_name(int priority)
    {
        return priority == PAUSE_GLOBAL ? "global" : "priority " + std::to_string(priority);
    }

    uint16_t pause_quanta()
    {
        return get_pause_timing() & 0xffff;
    }

    uint16_t pause_refresh()
    {
        return get_pause_timing() >> 16;
    }

    uint32_t get_pause_timing()
    {
        if (is_sw_emu) return sw_emu_pause_timing;
        return ip.read_register(PAUSE_TIMING_ADDRESS);
    }

    // A pause frame asks for quanta times 512 bit times and is repeated after refresh quanta.
    void set_pause_timing(uint16_t quanta, uint16_t refresh)
    {
        const uint32_t timing = (uint32_t(refresh) << 16) | quanta;
        if (is_sw_emu) {
            sw_emu_pause_timing = timing;
        } else {
            ip.write_register(PAUSE_TIMING_ADDRESS, timing);
        }
    }

    // Receive address filter
    // An enabled filter drops every frame before the RX FIFO whose destination is not the own address, broadcast
    // while accepted, a group while all groups are accepted, or a joined group, a disabled filter passes every frame.
    // A change applies from the next frame on.

    bool filter_enabled()
    {
        return get_filter_word(FILTER_ADDRESS) & FILTER_ENABLE;
    }

    void set_filter(bool enable)
    {
        set_filter_bit(FILTER_ENABLE, enable);
    }

    bool broadcast_accepted()
    {
        return get_filter_word(FILTER_ADDRESS) & FILTER_BROADCAST;
    }

    void set_broadcast(bool accept)
    {
        set_filter_bit(FILTER_BROADCAST, accept);
    }

    bool all_groups_accepted()
    {
        return get_filter_word(FILTER_ADDRESS) & FILTER_ALL_GROUPS;
    }

    void set_all_groups(bool accept)
    {
        set_filter_bit(FILTER_ALL_GROUPS, accept);
    }

    // The own unicast address, zero leaves it unset.
    uint64_t address()
    {
        return read_address(FILTER_OWN_ADDRESS) & 0xffffffffffffull;
    }

    void set_address(uint64_t mac)
    {
        if (mac >> 48 || (mac >> 40) & 1) throw std::invalid_argument("the own address must be a 48 bit unicast address");
        write_address(FILTER_OWN_ADDRESS, mac, false);
    }

    std::vector<uint64_t> groups()
    {
        std::vector<uint64_t> joined;
        for (unsigned i = 0; i < filter_groups; i++) {
            const uint64_t entry = read_address(group_address(i));
            if (entry >> 63) joined.push_back(entry & 0xffffffffffffull);
        }
        return joined;
    }

    // A group occupies one entry of the table, joining a joined group changes nothing.
    void join_group(uint64_t mac)
    {
        if (mac >> 48 || !((mac >> 40) & 1)) throw std::invalid_argument("a group address needs the group bit");
        unsigned free_entry = filter_groups;
        for (unsigned i = 0; i < filter_groups; i++) {
            const uint64_t entry = read_address(group_address(i));
            if ((entry >> 63) && (entry & 0xffffffffffffull) == mac) return;
            if (!(entry >> 63) && free_entry == filter_groups) free_entry = i;
        }
        if (free_entry == filter_groups) throw std::runtime_error("the group table of the receive filter is full");
        write_address(group_address(free_entry), mac, true);
    }

    void leave_group(uint64_t mac)
    {
        for (unsigned i = 0; i < filter_groups; i++) {
            const uint64_t entry = read_address(group_address(i));
            if ((entry >> 63) && (entry & 0xffffffffffffull) == mac) set_filter_word(group_address(i) + 4, uint32_t(mac >> 32));
        }
    }

    // FIFO status

    uint32_t get_fifo_status()
    {
        if (is_sw_emu) return 0;
        return ip.read_register(FIFO_STATUS_ADDRESS);
    }

    bool fifo_tx_is_prog_empty()
    {
        return (get_fifo_status() & FIFO_TX_PROG_EMPTY);
    }

    bool fifo_tx_is_almost_empty()
    {
        return (get_fifo_status() & FIFO_TX_ALMOST_EMPTY);
    }

    bool fifo_tx_is_prog_full()
    {
        return (get_fifo_status() & FIFO_TX_PROG_FULL);
    }

    bool fifo_tx_is_almost_full()
    {
        return (get_fifo_status() & FIFO_TX_ALMOST_FULL);
    }

    bool fifo_rx_is_prog_empty()
    {
        return (get_fifo_status() & FIFO_RX_PROG_EMPTY);
    }

    bool fifo_rx_is_almost_empty()
    {
        return (get_fifo_status() & FIFO_RX_ALMOST_EMPTY);
    }

    bool fifo_rx_is_prog_full()
    {
        return (get_fifo_status() & FIFO_RX_PROG_FULL);
    }

    bool fifo_rx_is_almost_full()
    {
        return (get_fifo_status() & FIFO_RX_ALMOST_FULL);
    }

    void print_fifo_status()
    {
        uint32_t fifo_status = get_fifo_status();
        for (uint32_t bit = 0; bit < 8; bit++) {
            if (fifo_status & (1 << bit)) {
                std::cout << fifo_status_name[bit] << std::endl;
            }
        }
    }

    // Counters

    // The sw_emu kernel has no MAC, every counter reads as zero.
    uint32_t get_counter(CounterWord word)
    {
        if (is_sw_emu) return 0;
        return ip.read_register(COUNTERS_ADDRESS + 4 * word);
    }

    // The high word is read twice, so a carry between the two reads does not combine two values.
    uint64_t get_counter64(CounterWord low)
    {
        const CounterWord high = CounterWord(low + 1);
        uint32_t high_before = get_counter(high);
        uint32_t low_value = get_counter(low);
        uint32_t high_after = get_counter(high);
        if (high_before != high_after) {
            low_value = get_counter(low);
        }
        return (uint64_t(high_after) << 32) | low_value;
    }

    Counters counters()
    {
        Counters c;
        c.tx_frames = get_counter(TX_FRAMES);
        c.rx_frames = get_counter(RX_FRAMES);
        c.rx_dropped_frames = get_counter(RX_DROPPED_FRAMES);
        c.tx_paused_count = get_counter(TX_PAUSED_COUNT);
        c.tx_paused_cycles = get_counter(TX_PAUSED_CYCLES);
        c.pause_request_count = get_counter(PAUSE_REQUEST_COUNT);
        c.pause_inflight_max = get_counter(PAUSE_INFLIGHT_MAX);
        c.rx_pause_frames = get_counter(RX_PAUSE_FRAMES);
        c.tx_pause_frames = get_counter(TX_PAUSE_FRAMES);
        c.rx_packets = get_counter64(RX_PACKETS);
        c.rx_good_packets = get_counter64(RX_GOOD_PACKETS);
        c.rx_bytes = get_counter64(RX_BYTES);
        c.rx_good_bytes = get_counter64(RX_GOOD_BYTES);
        c.rx_bad_fcs = get_counter(RX_BAD_FCS);
        c.rx_stomped_fcs = get_counter(RX_STOMPED_FCS);
        c.rx_undersize = get_counter(RX_UNDERSIZE);
        c.rx_fragment = get_counter(RX_FRAGMENT);
        c.rx_oversize = get_counter(RX_OVERSIZE);
        c.rx_toolong = get_counter(RX_TOOLONG);
        c.rx_jabber = get_counter(RX_JABBER);
        c.rx_small = get_counter(RX_SMALL);
        c.rx_large = get_counter(RX_LARGE);
        c.rx_user_pause = get_counter(RX_USER_PAUSE);
        c.rx_bad_code = get_counter(RX_BAD_CODE);
        c.tx_packets = get_counter64(TX_PACKETS);
        c.tx_good_packets = get_counter64(TX_GOOD_PACKETS);
        c.tx_bytes = get_counter64(TX_BYTES);
        c.tx_good_bytes = get_counter64(TX_GOOD_BYTES);
        c.tx_bad_fcs = get_counter(TX_BAD_FCS);
        c.tx_user_pause = get_counter(TX_USER_PAUSE);
        c.tx_frame_error = get_counter(TX_FRAME_ERROR);
        c.rx_filtered_frames = get_counter(RX_FILTERED_FRAMES);
        return c;
    }

    void print_counters()
    {
        Counters c = counters();
        std::cout << "TX frames: " << c.tx_frames << std::endl;
        std::cout << "RX frames: " << c.rx_frames << std::endl;
        std::cout << "RX dropped frames: " << c.rx_dropped_frames << std::endl;
        std::cout << "RX filtered frames: " << c.rx_filtered_frames << std::endl;
        std::cout << "TX packets: " << c.tx_packets << " good " << c.tx_good_packets << std::endl;
        std::cout << "TX bytes: " << c.tx_bytes << " good " << c.tx_good_bytes << std::endl;
        std::cout << "RX packets: " << c.rx_packets << " good " << c.rx_good_packets << std::endl;
        std::cout << "RX bytes: " << c.rx_bytes << " good " << c.rx_good_bytes << std::endl;
        std::cout << "RX frames with errors: " << c.frames_with_errors() << std::endl;
        std::cout << "RX bad FCS: " << c.rx_bad_fcs << std::endl;
        std::cout << "RX bad code: " << c.rx_bad_code << std::endl;
        std::cout << "pause frames: received " << c.rx_pause_frames << " sent " << c.tx_pause_frames << std::endl;
        std::cout << "priority pause frames: received " << c.rx_user_pause << " sent " << c.tx_user_pause << std::endl;
        std::cout << "TX paused: " << c.tx_paused_count << " times, " << c.tx_paused_cycles << " cycles" << std::endl;
        std::cout << "pause requests: " << c.pause_request_count << ", in flight maximum "
                  << c.pause_inflight_max << " beats" << std::endl;
    }

    // Reset routines

    void reset_core()
    {
        if (is_sw_emu) return;
        ip.write_register(CORE_RESET_ADDRESS, true);
        ip.write_register(CORE_RESET_ADDRESS, false);
    }

    void reset_counters()
    {
        if (is_sw_emu) return;
        ip.write_register(COUNTER_RESET_ADDRESS, true);
        ip.write_register(COUNTER_RESET_ADDRESS, false);
    }

    // Identification
    uint32_t instance_id = 0;
    int rank_id = 0;

    // Configuration
    uint8_t padding_mode = 0;
    uint32_t rx_fifo_depth = 0;
    uint32_t tx_fifo_depth = 0;
    bool rs_fec_default = false;
    int pause_priority_default = PAUSE_GLOBAL;
    bool hw_emu = false;
    uint16_t fifo_prog_full_threshold = 0;
    uint16_t fifo_prog_empty_threshold = 0;
    unsigned filter_groups = 0;

private:
    xrt::ip ip;
    xrt::kernel pipe_kernel;
    xrt::run pipe_run;
    xrt::bo control_bo;
    xrt::bo configuration_bo;
    xrt::bo filter_bo;
    bool is_emulation = false;
    bool is_sw_emu = false;
    bool sw_emu_shutdown_requested = false;
    bool sw_emu_shutdown_finished = false;
    uint32_t sw_emu_configuration = 0;
    uint32_t sw_emu_control = CONTROL_RX_PAUSE | CONTROL_TX_PAUSE;
    uint32_t sw_emu_pause_timing = 0x7fffffff;
    std::vector<unsigned int> sw_emu_filter;

    static uint32_t group_address(unsigned entry)
    {
        return FILTER_GROUPS_ADDRESS + 8 * entry;
    }

    uint32_t get_filter_word(uint32_t address)
    {
        if (is_sw_emu) return sw_emu_filter[(address - FILTER_ADDRESS) / 4];
        return ip.read_register(address);
    }

    void set_filter_word(uint32_t address, uint32_t value)
    {
        if (is_sw_emu) {
            sw_emu_filter[(address - FILTER_ADDRESS) / 4] = value;
            filter_bo.write(sw_emu_filter.data());
            filter_bo.sync(XCL_BO_SYNC_BO_TO_DEVICE);
        } else {
            ip.write_register(address, value);
        }
    }

    void set_filter_bit(uint32_t mask, bool enable)
    {
        const uint32_t control = get_filter_word(FILTER_ADDRESS);
        set_filter_word(FILTER_ADDRESS, enable ? (control | mask) : (control & ~mask));
    }

    // Bit 63 of the result carries the valid bit of a group entry.
    uint64_t read_address(uint32_t address)
    {
        const uint64_t high = get_filter_word(address + 4);
        return (high & 0x80000000u) << 32 | (high & 0xffffu) << 32 | get_filter_word(address);
    }

    // The low word goes first, so a free group entry turns valid only with its complete address.
    void write_address(uint32_t address, uint64_t mac, bool valid)
    {
        set_filter_word(address, uint32_t(mac));
        set_filter_word(address + 4, (uint32_t(mac >> 32) & 0xffffu) | (valid ? FILTER_GROUP_VALID : 0));
    }

    void read_configuration()
    {
        uint32_t configuration = get_configuration();
        padding_mode = configuration & PADDING_MODE;
        rx_fifo_depth = 1u << ((configuration & RX_FIFO_DEPTH_LOG2) >> 2);
        tx_fifo_depth = 1u << ((configuration & TX_FIFO_DEPTH_LOG2) >> 7);
        rs_fec_default = configuration & RS_FEC_DEFAULT;
        filter_groups = (configuration & FILTER_GROUPS) >> FILTER_GROUPS_SHIFT;
        pause_priority_default = pause_priority_of_class((configuration & PAUSE_CLASS_DEFAULT) >> PAUSE_CLASS_DEFAULT_SHIFT);
        hw_emu = configuration & HW_EMU;
        uint32_t fifo_thresholds = ip.read_register(FIFO_THRESHOLDS_ADDRESS);
        fifo_prog_full_threshold = (fifo_thresholds & 0xffff0000) >> 16;
        fifo_prog_empty_threshold = (fifo_thresholds & 0x0000ffff);
    }

    // The pipe kernel publishes its padding mode and its RS-FEC default as soon as it runs.
    void read_sw_emu_configuration()
    {
        uint32_t configuration = 0;
        const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(3);
        do {
            configuration_bo.sync(XCL_BO_SYNC_BO_FROM_DEVICE);
            configuration_bo.read(&configuration);
            if (configuration & SW_EMU_CONFIGURATION_READY) {
                sw_emu_configuration = configuration & ~SW_EMU_CONFIGURATION_READY;
                padding_mode = configuration & PADDING_MODE;
                rx_fifo_depth = 0;
                tx_fifo_depth = 0;
                rs_fec_default = configuration & RS_FEC_DEFAULT;
                filter_groups = (configuration & FILTER_GROUPS) >> FILTER_GROUPS_SHIFT;
                filter_bo.sync(XCL_BO_SYNC_BO_FROM_DEVICE);
                filter_bo.read(sw_emu_filter.data());
                if (rs_fec_default) sw_emu_control |= CONTROL_RS_FEC;
                const uint32_t pause_class = (configuration & PAUSE_CLASS_DEFAULT) >> PAUSE_CLASS_DEFAULT_SHIFT;
                pause_priority_default = pause_priority_of_class(pause_class);
                sw_emu_control |= pause_class << CONTROL_PAUSE_CLASS_SHIFT;
                hw_emu = false;
                fifo_prog_full_threshold = 0;
                fifo_prog_empty_threshold = 0;
                return;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(1));
        } while (std::chrono::steady_clock::now() < deadline);

        request_shutdown();
        throw std::runtime_error("timed out waiting for the sw_emu configuration");
    }

    void move_from(EthernetFlow&& other)
    {
        ip = std::move(other.ip);
        pipe_kernel = std::move(other.pipe_kernel);
        pipe_run = std::move(other.pipe_run);
        control_bo = std::move(other.control_bo);
        configuration_bo = std::move(other.configuration_bo);
        filter_bo = std::move(other.filter_bo);
        sw_emu_filter = std::move(other.sw_emu_filter);
        filter_groups = other.filter_groups;
        padding_mode = other.padding_mode;
        rx_fifo_depth = other.rx_fifo_depth;
        tx_fifo_depth = other.tx_fifo_depth;
        rs_fec_default = other.rs_fec_default;
        pause_priority_default = other.pause_priority_default;
        hw_emu = other.hw_emu;
        fifo_prog_full_threshold = other.fifo_prog_full_threshold;
        fifo_prog_empty_threshold = other.fifo_prog_empty_threshold;
        instance_id = other.instance_id;
        rank_id = other.rank_id;
        is_emulation = std::exchange(other.is_emulation, false);
        is_sw_emu = std::exchange(other.is_sw_emu, false);
        sw_emu_shutdown_requested = other.sw_emu_shutdown_requested;
        sw_emu_shutdown_finished = other.sw_emu_shutdown_finished;
        sw_emu_configuration = other.sw_emu_configuration;
        sw_emu_control = other.sw_emu_control;
        sw_emu_pause_timing = other.sw_emu_pause_timing;
        other.sw_emu_shutdown_requested = false;
        other.sw_emu_shutdown_finished = false;
    }
};

} // namespace ethernet_flow
