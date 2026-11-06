/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */

// Replaces the MAC kernel in sw_emu, the streams run through the named pipes of an emulated port.
// Short frames are padded like the kernel does, the configuration word carries the build parameters the host reads, the control word ends the kernel.
// Received pause frames end here like in the MAC, the port has no transmitter that a pause could stop.
// The receive address filter works like the kernel's, its settings mirror the filter registers from 0x100 on in the
// filter buffer, word 0 the control bits, words 1 and 2 the own address and two words per group entry from word 4 on.

#include <hls_stream.h>
#include <ap_int.h>
#include <ap_axi_sdata.h>

#ifndef __SYNTHESIS__
#include "ethernet_flow_pipe.h"
#include <thread>
#endif

#ifndef PADDING_MODE
#define PADDING_MODE 1
#endif

#ifndef RS_FEC
#define RS_FEC 1
#endif

#ifndef PAUSE_CLASS
#define PAUSE_CLASS 0
#endif

#ifndef RX_FILTER
#define RX_FILTER 1
#endif

#ifndef RX_FILTER_GROUPS
#define RX_FILTER_GROUPS 32
#endif

#define CONFIGURATION_READY (1u << 31)
#define RS_FEC_DEFAULT (1u << 12)
#define PAUSE_CLASS_SHIFT 14
#define FILTER_GROUPS_SHIFT 18
#define FILTER_ENABLE 1u
#define FILTER_BROADCAST 2u
#define FILTER_ALL_GROUPS 4u
#define FILTER_GROUP_VALID 0x80000000u
#define FILTER_OWN_WORD 1
#define FILTER_GROUP_WORD 4

using axis_packet = ap_axiu<512, 0, 0, 0>;

#ifndef __SYNTHESIS__
static const unsigned PAD_BYTES = PADDING_MODE == 2 ? 64 : 60;

// A frame shorter than the minimum is a single beat without its upper keep bits.
static void pad_frame(axis_packet &pkt, bool first) {
    if (PADDING_MODE == 0 || !first || !pkt.last || pkt.keep.bit(PAD_BYTES - 1)) return;
    for (unsigned i = 0; i < 64; i++) {
        if (!pkt.keep.bit(i)) pkt.data.range(i * 8 + 7, i * 8) = 0;
        pkt.keep.bit(i) = i < PAD_BYTES;
    }
}

static void encode(uint8_t record[ETHERNET_FLOW_PIPE_RECORD_BYTES], const axis_packet &pkt) {
    uint8_t data[ETHERNET_FLOW_PIPE_DATA_BYTES];
    for (unsigned i = 0; i < ETHERNET_FLOW_PIPE_DATA_BYTES; i++) data[i] = pkt.data.range(i * 8 + 7, i * 8);
    ethernet_flow_pipe_encode(record, data, pkt.keep.to_uint64(), pkt.last != 0);
}

// The destination of a frame is its first record's first six bytes, the first byte most significant.
static bool accepted(volatile unsigned int *filter, const uint8_t record[ETHERNET_FLOW_PIPE_RECORD_BYTES]) {
    const unsigned int control = filter[0];
    if (!(control & FILTER_ENABLE)) return true;
    uint64_t destination = 0;
    for (unsigned i = 0; i < 6; i++) destination = destination << 8 | record[i];
    const uint64_t own = uint64_t(filter[FILTER_OWN_WORD + 1] & 0xffffu) << 32 | filter[FILTER_OWN_WORD];
    if (own != 0 && destination == own) return true;
    if ((control & FILTER_BROADCAST) && destination == 0xffffffffffffull) return true;
    const bool group = record[0] & 1;
    if ((control & FILTER_ALL_GROUPS) && group) return true;
    for (unsigned i = 0; group && i < RX_FILTER_GROUPS; i++) {
        const unsigned int high = filter[FILTER_GROUP_WORD + 2 * i + 1];
        const uint64_t address = uint64_t(high & 0xffffu) << 32 | filter[FILTER_GROUP_WORD + 2 * i];
        if ((high & FILTER_GROUP_VALID) && destination == address) return true;
    }
    return false;
}

static bool decode(const uint8_t record[ETHERNET_FLOW_PIPE_RECORD_BYTES], axis_packet &pkt) {
    for (unsigned i = 0; i < ETHERNET_FLOW_PIPE_DATA_BYTES; i++) pkt.data.range(i * 8 + 7, i * 8) = record[i];
    pkt.keep = ethernet_flow_pipe_keep(record);
    const uint32_t last = ethernet_flow_pipe_last(record);
    pkt.last = last != 0;
    return last <= 1;
}
#endif

extern "C" {

void ethernet_flow_sw_emu(
    hls::stream<axis_packet> &tx_axis,
    hls::stream<axis_packet> &rx_axis,
    unsigned int instance,
    volatile unsigned int *control,
    volatile unsigned int *configuration,
    volatile unsigned int *filter
) {
    filter[0] = RX_FILTER ? FILTER_ENABLE : 0;
    *configuration = CONFIGURATION_READY | PADDING_MODE | (RS_FEC ? RS_FEC_DEFAULT : 0) | (PAUSE_CLASS << PAUSE_CLASS_SHIFT) |
                     (RX_FILTER_GROUPS << FILTER_GROUPS_SHIFT);

#ifdef __SYNTHESIS__
    axis_packet pkt = tx_axis.read();
    rx_axis.write(pkt);
    *control = 0;
#else
    ethernet_flow_port port = ETHERNET_FLOW_PORT_INIT;
    if (ethernet_flow_port_locate_rank(&port, instance) < 0) {
        fprintf(stderr, "ethernet_flow_sw_emu[%u]: ETHERNET_FLOW_PIPE_DIR or the rank is missing\n", instance);
        return;
    }
    int state;
    while ((state = ethernet_flow_port_open(&port)) == 0 && *control == 0) {
        usleep(1000);
    }
    if (state < 0) {
        fprintf(stderr, "ethernet_flow_sw_emu[%u]: pipe open failed: %s\n", instance, strerror(errno));
        ethernet_flow_port_close(&port);
        return;
    }
    if (state == 1) fprintf(stderr, "ethernet_flow_sw_emu[%u]: port %s connected\n", instance, port.output_path);

    std::thread tx_thread([&tx_axis, &port, control]() {
        bool first = true;
        while (*control == 0) {
            if (tx_axis.empty()) {
                usleep(100);
                continue;
            }
            axis_packet pkt = tx_axis.read();
            pad_frame(pkt, first);
            first = pkt.last != 0;
            uint8_t record[ETHERNET_FLOW_PIPE_RECORD_BYTES];
            encode(record, pkt);
            int result;
            while ((result = ethernet_flow_port_write(&port, record)) == 0 && *control == 0) {
                usleep(100);
            }
            if (result < 0) break;
        }
    });

    bool rx_first = true;
    bool rx_drop = false;
    while (*control == 0) {
        uint8_t record[ETHERNET_FLOW_PIPE_RECORD_BYTES];
        const int result = ethernet_flow_port_read(&port, record);
        if (result < 0) break;
        if (result == 0) {
            usleep(100);
            continue;
        }
        if (rx_first) rx_drop = ethernet_flow_pipe_control_opcode(record) != 0 || !accepted(filter, record);
        rx_first = ethernet_flow_pipe_last(record) != 0;
        if (rx_drop) continue;
        axis_packet pkt;
        if (!decode(record, pkt)) break;
        rx_axis.write(pkt);
    }
    tx_thread.join();
    ethernet_flow_port_close(&port);

    fprintf(stderr, "ethernet_flow_sw_emu[%u]: shutdown\n", instance);
#endif
}

}
