// Copyright (c) 2026 Gerrit Pape.
// SPDX-License-Identifier: MIT

#pragma once

#include "../common/EthernetFlow.hpp"
#include <sys/stat.h>
#include <unistd.h>
#include <experimental/xrt_ip.h>
#include <xrt/xrt_bo.h>
#include <xrt/xrt_device.h>
#include <xrt/xrt_kernel.h>

namespace ethernet_flow {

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
    uint32_t own_default_low = 0;
    uint32_t own_default_high = 0;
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
                own_default_low = filter[(FILTER_OWN_ADDRESS - FILTER_ADDRESS) / 4];
                own_default_high = filter[(FILTER_OWN_ADDRESS - FILTER_ADDRESS) / 4 + 1];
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
        filter[(FILTER_OWN_ADDRESS - FILTER_ADDRESS) / 4] = own_default_low;
        filter[(FILTER_OWN_ADDRESS - FILTER_ADDRESS) / 4 + 1] = own_default_high;
        sync_filter();
        control[CONTROL_MAX_FRAME] = max_frame_default;
        sync_control();
        // The own address of the build is the pause source like in the CMAC IP.
        const uint64_t own_default = uint64_t(own_default_high & 0xffffu) << 32 | own_default_low;
        const uint64_t source = own_default != 0 ? own_default : 0x0200000000feull | uint64_t(port_) << 8;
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


template <> struct RegisterFactory<xrt::device, xrt::uuid> {
    static std::unique_ptr<Registers> open(uint32_t port, const xrt::device &device, const xrt::uuid &image)
    {
        if (EthernetFlow::sw_emu()) return std::make_unique<SwEmuRegisters>(device, image, port);
        return std::make_unique<XrtRegisters>(device, image, EthernetFlow::compute_unit(port));
    }
};

}
