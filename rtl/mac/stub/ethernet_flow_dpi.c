/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */

// DPI-C side of the hw_emu MAC stub, one emulated port per kernel instance.

#include "../../../include/ethernet_flow_pipe.h"
#include <svdpi.h>

#define MAX_INSTANCES 2

static ethernet_flow_port ports[MAX_INSTANCES] = {ETHERNET_FLOW_PORT_INIT, ETHERNET_FLOW_PORT_INIT};
static bool shortened[MAX_INSTANCES];

#ifdef __cplusplus
extern "C" {
#endif

// Returns 1 once both pipes are open, 0 while the other side has not opened its end, -1 on failure.
// The transmit pipe of the port gets the buffer of a short cable once it is open.
int ethernet_flow_dpi_open(int instance) {
    if (instance < 0 || instance >= MAX_INSTANCES) return -1;
    ethernet_flow_port *port = &ports[instance];
    if (!port->input_path[0] && ethernet_flow_port_locate_rank(port, (unsigned)instance) < 0) return -1;
    int result = ethernet_flow_port_open(port);
    if (result == 1 && !shortened[instance]) {
        if (ethernet_flow_pipe_shorten(port->tx) < 0) return -1;
        shortened[instance] = true;
    }
    return result;
}

// The caller retains its beat until the complete record is accepted.
// The flags of a beat carry ETHERNET_FLOW_PIPE_LAST and, on the last beat of a damaged frame, ETHERNET_FLOW_PIPE_ERROR.
int ethernet_flow_dpi_write(int instance, const svBitVecVal *data, const svBitVecVal *keep, int flags) {
    if (instance < 0 || instance >= MAX_INSTANCES) return -1;
    uint8_t bytes[ETHERNET_FLOW_PIPE_DATA_BYTES];
    uint8_t record[ETHERNET_FLOW_PIPE_RECORD_BYTES];
    for (unsigned i = 0; i < ETHERNET_FLOW_PIPE_DATA_BYTES; ++i) bytes[i] = (uint8_t)(data[i / 4] >> (8 * (i % 4)));
    ethernet_flow_pipe_encode_flags(record, bytes, (uint64_t)keep[0] | ((uint64_t)keep[1] << 32), (uint32_t)flags);
    return ethernet_flow_port_write(&ports[instance], record);
}

int ethernet_flow_dpi_read(int instance, svBitVecVal *data, svBitVecVal *keep, int *flags) {
    if (instance < 0 || instance >= MAX_INSTANCES) return -1;
    uint8_t record[ETHERNET_FLOW_PIPE_RECORD_BYTES];
    int result = ethernet_flow_port_read(&ports[instance], record);
    if (result != 1) return result;
    memset(data, 0, ETHERNET_FLOW_PIPE_DATA_BYTES);
    for (unsigned i = 0; i < ETHERNET_FLOW_PIPE_DATA_BYTES; ++i) data[i / 4] |= (uint32_t)record[i] << (8 * (i % 4));
    uint64_t mask = ethernet_flow_pipe_keep(record);
    keep[0] = (uint32_t)mask;
    keep[1] = (uint32_t)(mask >> 32);
    if (!ethernet_flow_pipe_flags_valid(record)) return -1;
    *flags = (int)ethernet_flow_pipe_flags(record);
    return 1;
}

void ethernet_flow_dpi_close(int instance) {
    if (instance < 0 || instance >= MAX_INSTANCES) return;
    ethernet_flow_port_close(&ports[instance]);
    shortened[instance] = false;
}

#ifdef __cplusplus
}
#endif
