/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */

// Emulated ports exchange stream beats through named pipes laid out by topomux.
// The port of instance i on rank r owns the FIFO rank{r}/link_i{i}_tx under ETHERNET_FLOW_PIPE_DIR and reads
// rank{r}/link_i{i}_rx, a link to the tx FIFO of its peer, or to its own FIFO for a loopback.
// A device such as the software switch owns a directory named after it with the same layout, eth/link_i{p}_tx.
// A record carries one beat, 64 data bytes, 8 keep bytes and 4 flag bytes in little endian order.
// Pause frames travel as MAC control frames of one record like on a real link.

#ifndef ETHERNET_FLOW_PIPE_H
#define ETHERNET_FLOW_PIPE_H

// F_SETPIPE_SZ is a Linux extension.
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define ETHERNET_FLOW_PIPE_DATA_BYTES 64
#define ETHERNET_FLOW_PIPE_KEEP_BYTES 8
#define ETHERNET_FLOW_PIPE_LAST_BYTES 4
#define ETHERNET_FLOW_PIPE_RECORD_BYTES 76
#define ETHERNET_FLOW_PIPE_PATH_BYTES 4096

// Opcodes of the global pause of IEEE 802.3 annex 31B and the priority pause of IEEE 802.1Qbb.
#define ETHERNET_FLOW_PAUSE_GLOBAL 0x0001u
#define ETHERNET_FLOW_PAUSE_PRIORITY 0x0101u

// The flags word marks the last beat of a frame and, on the last beat only, a damaged frame.
// A damaged frame is one the sender aborted or cut at its length limit, the receiving MAC sees a bad frame check sequence.
#define ETHERNET_FLOW_PIPE_LAST 1u
#define ETHERNET_FLOW_PIPE_ERROR 2u

// Byte zero carries stream data bits seven through zero.
static inline void ethernet_flow_pipe_encode_flags(uint8_t record[ETHERNET_FLOW_PIPE_RECORD_BYTES],
                                                   const uint8_t data[ETHERNET_FLOW_PIPE_DATA_BYTES],
                                                   uint64_t keep, uint32_t flags) {
  memcpy(record, data, ETHERNET_FLOW_PIPE_DATA_BYTES);
  for (unsigned i = 0; i < ETHERNET_FLOW_PIPE_KEEP_BYTES; ++i)
    record[ETHERNET_FLOW_PIPE_DATA_BYTES + i] = (uint8_t)(keep >> (8 * i));
  for (unsigned i = 0; i < ETHERNET_FLOW_PIPE_LAST_BYTES; ++i)
    record[ETHERNET_FLOW_PIPE_DATA_BYTES + ETHERNET_FLOW_PIPE_KEEP_BYTES + i] = (uint8_t)(flags >> (8 * i));
}

static inline void ethernet_flow_pipe_encode(uint8_t record[ETHERNET_FLOW_PIPE_RECORD_BYTES],
                                             const uint8_t data[ETHERNET_FLOW_PIPE_DATA_BYTES],
                                             uint64_t keep, bool last) {
  ethernet_flow_pipe_encode_flags(record, data, keep, last ? ETHERNET_FLOW_PIPE_LAST : 0);
}

static inline uint64_t ethernet_flow_pipe_keep(const uint8_t record[ETHERNET_FLOW_PIPE_RECORD_BYTES]) {
  uint64_t keep = 0;
  for (unsigned i = 0; i < ETHERNET_FLOW_PIPE_KEEP_BYTES; ++i)
    keep |= (uint64_t)record[ETHERNET_FLOW_PIPE_DATA_BYTES + i] << (8 * i);
  return keep;
}

static inline uint32_t ethernet_flow_pipe_flags(const uint8_t record[ETHERNET_FLOW_PIPE_RECORD_BYTES]) {
  uint32_t flags = 0;
  for (unsigned i = 0; i < ETHERNET_FLOW_PIPE_LAST_BYTES; ++i)
    flags |= (uint32_t)record[ETHERNET_FLOW_PIPE_DATA_BYTES + ETHERNET_FLOW_PIPE_KEEP_BYTES + i] << (8 * i);
  return flags;
}

static inline uint32_t ethernet_flow_pipe_last(const uint8_t record[ETHERNET_FLOW_PIPE_RECORD_BYTES]) {
  return ethernet_flow_pipe_flags(record) & ETHERNET_FLOW_PIPE_LAST;
}

static inline bool ethernet_flow_pipe_error(const uint8_t record[ETHERNET_FLOW_PIPE_RECORD_BYTES]) {
  return (ethernet_flow_pipe_flags(record) & ETHERNET_FLOW_PIPE_ERROR) != 0;
}

// Any other flags word means the pipe lost the record boundaries.
static inline bool ethernet_flow_pipe_flags_valid(const uint8_t record[ETHERNET_FLOW_PIPE_RECORD_BYTES]) {
  const uint32_t flags = ethernet_flow_pipe_flags(record);
  return flags == 0 || flags == ETHERNET_FLOW_PIPE_LAST || flags == (ETHERNET_FLOW_PIPE_LAST | ETHERNET_FLOW_PIPE_ERROR);
}

// Returns the opcode of a MAC control frame of one record, or zero for any other record.
// The record must start a frame, the reserved address 01-80-C2-00-00-01 and EtherType 0x8808 mark the frame.
static inline unsigned ethernet_flow_pipe_control_opcode(const uint8_t record[ETHERNET_FLOW_PIPE_RECORD_BYTES]) {
  static const uint8_t address[6] = {0x01, 0x80, 0xc2, 0x00, 0x00, 0x01};
  if (ethernet_flow_pipe_flags(record) != ETHERNET_FLOW_PIPE_LAST || memcmp(record, address, sizeof(address)) || record[12] != 0x88 ||
      record[13] != 0x08)
    return 0;
  return (unsigned)record[14] << 8 | record[15];
}

// The pipe buffer holds the data in flight between two ports, one page keeps it as short as a cable,
// because the RX FIFO absorbs only a limited amount of data after a pause request.
static inline int ethernet_flow_pipe_shorten(int fd) {
  return fcntl(fd, F_SETPIPE_SZ, 4096) < 0 ? -1 : 0;
}

// The rank comes from the MPI launcher or from ETHERNET_FLOW_RANK, a single process is rank zero.
static inline int ethernet_flow_pipe_rank(void) {
  const char *value = getenv("OMPI_COMM_WORLD_RANK");
  if (!value) value = getenv("PMIX_RANK");
  if (!value) value = getenv("ETHERNET_FLOW_RANK");
  if (!value) return 0;
  char *end;
  long rank = strtol(value, &end, 10);
  return *value && !*end && rank >= 0 && rank <= 65535 ? (int)rank : -1;
}

typedef struct {
  int rx, tx;
  size_t received, sent;
  uint8_t input[ETHERNET_FLOW_PIPE_RECORD_BYTES], output[ETHERNET_FLOW_PIPE_RECORD_BYTES];
  char input_path[ETHERNET_FLOW_PIPE_PATH_BYTES], output_path[ETHERNET_FLOW_PIPE_PATH_BYTES];
} ethernet_flow_port;

#define ETHERNET_FLOW_PORT_INIT {-1, -1, 0, 0, {0}, {0}, {0}, {0}}

static inline bool ethernet_flow_pipe_is_fifo(const char *path) {
  struct stat info;
  return stat(path, &info) == 0 && S_ISFIFO(info.st_mode);
}

// Points the port at link_i{link}_rx and link_i{link}_tx of a directory.
static inline int ethernet_flow_port_locate(ethernet_flow_port *port, const char *directory, unsigned link) {
  if (snprintf(port->input_path, sizeof(port->input_path), "%s/link_i%u_rx", directory, link) >=
          (int)sizeof(port->input_path) ||
      snprintf(port->output_path, sizeof(port->output_path), "%s/link_i%u_tx", directory, link) >=
          (int)sizeof(port->output_path))
    return -1;
  return 0;
}

// Points the port of an instance at the rank directory of this process under ETHERNET_FLOW_PIPE_DIR.
static inline int ethernet_flow_port_locate_rank(ethernet_flow_port *port, unsigned instance) {
  const char *directory = getenv("ETHERNET_FLOW_PIPE_DIR");
  int rank = ethernet_flow_pipe_rank();
  char path[ETHERNET_FLOW_PIPE_PATH_BYTES];
  if (!directory || rank < 0) return -1;
  if (snprintf(path, sizeof(path), "%s/rank%d", directory, rank) >= (int)sizeof(path)) return -1;
  return ethernet_flow_port_locate(port, path, instance);
}

// Both pipes of a located port exist, the receive side resolves to the FIFO of the peer.
static inline bool ethernet_flow_port_present(const ethernet_flow_port *port) {
  return port->input_path[0] && ethernet_flow_pipe_is_fifo(port->input_path) &&
         ethernet_flow_pipe_is_fifo(port->output_path);
}

// Returns 1 once both pipes are open, 0 while the topology lacks the port or the peer has not opened its receive end,
// -1 on failure, so a port without a link in the topology stays down.
static inline int ethernet_flow_port_open(ethernet_flow_port *port) {
  if (!port->input_path[0]) return -1;
  if (port->rx >= 0 && port->tx >= 0) return 1;
  signal(SIGPIPE, SIG_IGN);
  if (port->rx < 0) port->rx = open(port->input_path, O_RDONLY | O_NONBLOCK);
  if (port->rx < 0) return errno == ENOENT ? 0 : -1;
  if (port->tx < 0) port->tx = open(port->output_path, O_WRONLY | O_NONBLOCK);
  if (port->tx < 0 && errno != ENXIO && errno != ENOENT) return -1;
  return port->tx >= 0;
}

// Returns 1 with a complete record, 0 while the record is incomplete, -1 when the other side went away.
static inline int ethernet_flow_port_read(ethernet_flow_port *port, uint8_t record[ETHERNET_FLOW_PIPE_RECORD_BYTES]) {
  ssize_t count = read(port->rx, port->input + port->received, ETHERNET_FLOW_PIPE_RECORD_BYTES - port->received);
  if (count < 0) return errno == EAGAIN || errno == EINTR ? 0 : -1;
  if (count == 0 && port->received != 0) return -1;
  port->received += (size_t)count;
  if (port->received != ETHERNET_FLOW_PIPE_RECORD_BYTES) return 0;
  memcpy(record, port->input, ETHERNET_FLOW_PIPE_RECORD_BYTES);
  port->received = 0;
  return 1;
}

// The caller retains its record until the complete record is accepted.
static inline int ethernet_flow_port_write(ethernet_flow_port *port,
                                           const uint8_t record[ETHERNET_FLOW_PIPE_RECORD_BYTES]) {
  if (port->tx < 0) return 0;
  if (port->sent == 0) memcpy(port->output, record, ETHERNET_FLOW_PIPE_RECORD_BYTES);
  ssize_t count = write(port->tx, port->output + port->sent, ETHERNET_FLOW_PIPE_RECORD_BYTES - port->sent);
  if (count < 0) return errno == EAGAIN || errno == EINTR ? 0 : -1;
  port->sent += (size_t)count;
  if (port->sent != ETHERNET_FLOW_PIPE_RECORD_BYTES) return 0;
  port->sent = 0;
  return 1;
}

static inline void ethernet_flow_port_close(ethernet_flow_port *port) {
  if (port->rx >= 0) close(port->rx);
  if (port->tx >= 0) close(port->tx);
  port->rx = port->tx = -1;
  port->received = port->sent = 0;
}

#endif
