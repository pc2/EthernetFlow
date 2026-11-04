/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */

// Software switch between emulated ports.
// It owns a device directory laid out by topomux, port p reads the pipe link_i{p}_rx and writes link_i{p}_tx.
// Whole frames are read from a port and queued to the port that learned the destination address,
// an unknown unicast address and every group address reach every other port.
// A frame waits in front of a slow port instead of being dropped, a malformed stream disables its port
// until its pipes are created anew.

#define _POSIX_C_SOURCE 200809L

#include "ethernet_flow_pipe.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define MAX_PORTS 64
#define MAX_ADDRESSES 1024
#define DISCOVERY_MS 100

struct frame {
  size_t beats;
  unsigned references;
  uint64_t targets;
  uint8_t data[];
};

struct queued_frame {
  struct frame *frame;
  size_t offset;
  struct queued_frame *next;
};

struct port {
  bool present, seen, failed, complete;
  struct stat input, output;
  int in_fd, out_fd;
  uint8_t record[ETHERNET_FLOW_PIPE_RECORD_BYTES];
  size_t record_bytes;
  struct frame *incoming;
  struct queued_frame *head, *tail;
  size_t queued_beats;
};

struct address {
  uint8_t mac[6];
  unsigned port;
};

static struct port ports[MAX_PORTS];
static struct address addresses[MAX_ADDRESSES];
static size_t address_count;
static size_t frame_limit = 152, queue_limit = 4096;
static int root_fd = -1;
static volatile sig_atomic_t stopping;
static bool trace_frames;
static uint64_t received_frames, delivered_frames, flooded_frames, dropped_frames;

static void stop(int signum) {
  (void)signum;
  stopping = 1;
}

static void fatal(const char *message) {
  perror(message);
  exit(EXIT_FAILURE);
}

static void *allocate(size_t bytes) {
  void *result = calloc(1, bytes);
  if (!result)
    fatal("allocate");
  return result;
}

static void release_frame(struct frame *frame) {
  if (frame && --frame->references == 0)
    free(frame);
}

static bool same_file(const struct stat *a, const struct stat *b) {
  return a->st_dev == b->st_dev && a->st_ino == b->st_ino;
}

static void pipe_name(char name[32], unsigned index, const char *direction) {
  snprintf(name, 32, "link_i%u_%s", index, direction);
}

static void forget_port(unsigned index) {
  size_t kept = 0;
  for (size_t i = 0; i < address_count; ++i)
    if (addresses[i].port != index)
      addresses[kept++] = addresses[i];
  address_count = kept;
}

static void clear_port(unsigned index) {
  struct port *port = &ports[index];
  if (port->in_fd >= 0)
    close(port->in_fd);
  if (port->out_fd >= 0)
    close(port->out_fd);
  port->in_fd = port->out_fd = -1;
  release_frame(port->incoming);
  port->incoming = NULL;
  port->record_bytes = 0;
  port->complete = false;
  while (port->head) {
    struct queued_frame *node = port->head;
    port->head = node->next;
    release_frame(node->frame);
    free(node);
  }
  port->tail = NULL;
  port->queued_beats = 0;
  // A port that comes back must not inherit queued copies or addresses from its earlier life.
  for (unsigned i = 0; i < MAX_PORTS; ++i)
    if (ports[i].incoming && ports[i].complete)
      ports[i].incoming->targets &= ~(UINT64_C(1) << index);
  forget_port(index);
}

static void fail_port(unsigned index, const char *reason) {
  fprintf(stderr, "port %u disabled, %s, create its pipes anew to reconnect\n", index, reason);
  clear_port(index);
  ports[index].failed = true;
}

static bool parse_port(const char *name, unsigned *index) {
  unsigned value;
  int consumed = 0;
  if (sscanf(name, "link_i%u_tx%n", &value, &consumed) != 1 || name[consumed] != '\0' ||
      value >= MAX_PORTS)
    return false;
  char canonical[32];
  pipe_name(canonical, value, "tx");
  if (strcmp(canonical, name))
    return false;
  *index = value;
  return true;
}

// Every link_i{p}_tx FIFO with a link_i{p}_rx that resolves to a FIFO is a port, pipes created anew replace the port.
static void discover(void) {
  int scan_fd = openat(root_fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
  if (scan_fd < 0)
    fatal("open switch directory");
  DIR *directory = fdopendir(scan_fd);
  if (!directory)
    fatal("scan switch directory");
  for (unsigned i = 0; i < MAX_PORTS; ++i)
    ports[i].seen = false;
  struct dirent *entry;
  while ((entry = readdir(directory))) {
    unsigned index;
    char rx_name[32];
    struct stat in_stat, out_stat, opened;
    if (!parse_port(entry->d_name, &index))
      continue;
    pipe_name(rx_name, index, "rx");
    bool valid = fstatat(root_fd, entry->d_name, &out_stat, AT_SYMLINK_NOFOLLOW) == 0 &&
                 S_ISFIFO(out_stat.st_mode) && fstatat(root_fd, rx_name, &in_stat, 0) == 0 &&
                 S_ISFIFO(in_stat.st_mode);
    if (!valid)
      continue;
    if (ports[index].present && same_file(&ports[index].input, &in_stat) &&
        same_file(&ports[index].output, &out_stat)) {
      ports[index].seen = true;
      continue;
    }
    if (ports[index].present)
      clear_port(index);
    ports[index].present = false;
    ports[index].failed = false;
    int fd = openat(root_fd, rx_name, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0)
      continue;
    if (fstat(fd, &opened) < 0 || !same_file(&opened, &in_stat)) {
      close(fd);
      continue;
    }
    ports[index] = (struct port){.present = true,
                                 .seen = true,
                                 .input = in_stat,
                                 .output = out_stat,
                                 .in_fd = fd,
                                 .out_fd = -1};
    fprintf(stderr, "port %u ready\n", index);
  }
  closedir(directory);
  for (unsigned i = 0; i < MAX_PORTS; ++i)
    if (ports[i].present && !ports[i].seen) {
      fprintf(stderr, "port %u removed\n", i);
      clear_port(i);
      ports[i].present = false;
    }
}

static void print_mac(FILE *out, const uint8_t *mac) {
  fprintf(out, "%02x:%02x:%02x:%02x:%02x:%02x", mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);
}

// The source address of a frame moves to the port it arrived on, a group address is never learned.
static void learn(unsigned index, const uint8_t *mac) {
  if (mac[0] & 1)
    return;
  for (size_t i = 0; i < address_count; ++i)
    if (!memcmp(addresses[i].mac, mac, 6)) {
      if (addresses[i].port != index) {
        addresses[i].port = index;
        if (trace_frames) {
          fprintf(stderr, "learned ");
          print_mac(stderr, mac);
          fprintf(stderr, " on port %u\n", index);
        }
      }
      return;
    }
  if (address_count == MAX_ADDRESSES)
    return;
  memcpy(addresses[address_count].mac, mac, 6);
  addresses[address_count].port = index;
  ++address_count;
  if (trace_frames) {
    fprintf(stderr, "learned ");
    print_mac(stderr, mac);
    fprintf(stderr, " on port %u\n", index);
  }
}

static uint64_t other_ports(unsigned source) {
  uint64_t mask = 0;
  for (unsigned i = 0; i < MAX_PORTS; ++i)
    if (i != source && ports[i].present && !ports[i].failed)
      mask |= UINT64_C(1) << i;
  return mask;
}

// A learned unicast address reaches its port, everything else is flooded.
static uint64_t destinations(unsigned source, const uint8_t *mac, bool *flooded) {
  *flooded = true;
  if (mac[0] & 1)
    return other_ports(source);
  for (size_t i = 0; i < address_count; ++i)
    if (!memcmp(addresses[i].mac, mac, 6)) {
      *flooded = false;
      unsigned port = addresses[i].port;
      if (port == source || !ports[port].present || ports[port].failed)
        return 0;
      return UINT64_C(1) << port;
    }
  return other_ports(source);
}

static bool forward_frame(struct port *port) {
  struct frame *frame = port->incoming;
  for (unsigned i = 0; i < MAX_PORTS; ++i)
    if ((frame->targets & (UINT64_C(1) << i)) &&
        frame->beats > queue_limit - ports[i].queued_beats)
      return false;
  // Reserve every recipient before exposing any copy to a receiver.
  for (unsigned i = 0; i < MAX_PORTS; ++i) {
    if (!(frame->targets & (UINT64_C(1) << i)))
      continue;
    struct queued_frame *node = allocate(sizeof(*node));
    node->frame = frame;
    ++frame->references;
    if (ports[i].tail)
      ports[i].tail->next = node;
    else
      ports[i].head = node;
    ports[i].tail = node;
    ports[i].queued_beats += frame->beats;
  }
  if (!frame->targets)
    ++dropped_frames;
  release_frame(frame);
  port->incoming = NULL;
  port->complete = false;
  return true;
}

static bool receive_frame(unsigned index) {
  struct port *port = &ports[index];
  if (port->complete)
    return forward_frame(port);
  bool progress = false;
  while (!stopping) {
    ssize_t bytes = read(port->in_fd, port->record + port->record_bytes,
                         ETHERNET_FLOW_PIPE_RECORD_BYTES - port->record_bytes);
    if (bytes < 0) {
      if (errno == EINTR)
        continue;
      if (errno != EAGAIN && errno != EWOULDBLOCK)
        fail_port(index, "input read failed");
      return progress;
    }
    if (!bytes) {
      if (port->record_bytes || port->incoming)
        fail_port(index, "writer closed during a frame");
      return progress;
    }
    progress = true;
    port->record_bytes += (size_t)bytes;
    if (port->record_bytes != ETHERNET_FLOW_PIPE_RECORD_BYTES)
      continue;
    uint32_t last = ethernet_flow_pipe_last(port->record);
    size_t beats = port->incoming ? port->incoming->beats : 0;
    if (last > 1 || (!beats && (ethernet_flow_pipe_keep(port->record) & 4095) != 4095)) {
      fail_port(index, "invalid AXI record or address bytes");
      return true;
    }
    if (beats == frame_limit || (beats + 1 == frame_limit && !last)) {
      fail_port(index, "frame exceeds configured beat limit");
      return true;
    }
    struct frame *frame =
        realloc(port->incoming,
                sizeof(*frame) + (beats + 1) * ETHERNET_FLOW_PIPE_RECORD_BYTES);
    if (!frame)
      fatal("allocate frame");
    if (!beats) {
      frame->references = 1;
      frame->targets = 0;
    }
    frame->beats = beats + 1;
    memcpy(frame->data + beats * ETHERNET_FLOW_PIPE_RECORD_BYTES, port->record,
           ETHERNET_FLOW_PIPE_RECORD_BYTES);
    port->incoming = frame;
    port->record_bytes = 0;
    if (last) {
      bool flooded;
      port->complete = true;
      learn(index, frame->data + 6);
      frame->targets = destinations(index, frame->data, &flooded);
      ++received_frames;
      if (flooded && frame->targets)
        ++flooded_frames;
      if (trace_frames) {
        fprintf(stderr, "frame=%" PRIu64 " port=%u from=", received_frames, index);
        print_mac(stderr, frame->data + 6);
        fprintf(stderr, " to=");
        print_mac(stderr, frame->data);
        fprintf(stderr, " beats=%zu %s\n", frame->beats,
                !frame->targets ? "dropped" : flooded ? "flooded" : "delivered");
      }
      forward_frame(port);
      return true;
    }
  }
  return progress;
}

static bool transmit_frame(unsigned index) {
  struct port *port = &ports[index];
  if (!port->head)
    return false;
  if (port->out_fd < 0) {
    char tx_name[32];
    pipe_name(tx_name, index, "tx");
    port->out_fd = openat(root_fd, tx_name, O_WRONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    if (port->out_fd < 0)
      return false;
    struct stat opened;
    if (fstat(port->out_fd, &opened) < 0 || !same_file(&opened, &port->output)) {
      close(port->out_fd);
      port->out_fd = -1;
      return false;
    }
  }
  struct queued_frame *node = port->head;
  size_t length = node->frame->beats * ETHERNET_FLOW_PIPE_RECORD_BYTES;
  ssize_t bytes = write(port->out_fd, node->frame->data + node->offset,
                        length - node->offset);
  if (bytes < 0) {
    if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)
      fail_port(index, "receiver disconnected or output write failed");
    return false;
  }
  size_t before = node->offset / ETHERNET_FLOW_PIPE_RECORD_BYTES;
  node->offset += (size_t)bytes;
  port->queued_beats -= node->offset / ETHERNET_FLOW_PIPE_RECORD_BYTES - before;
  if (node->offset == length) {
    port->head = node->next;
    if (!port->head)
      port->tail = NULL;
    release_frame(node->frame);
    free(node);
    ++delivered_frames;
  }
  return bytes > 0;
}

static uint64_t milliseconds(void) {
  struct timespec now;
  if (clock_gettime(CLOCK_MONOTONIC, &now))
    fatal("clock_gettime");
  return (uint64_t)now.tv_sec * 1000 + (uint64_t)now.tv_nsec / 1000000;
}

static size_t positive_number(const char *value) {
  char *end;
  errno = 0;
  unsigned long number = strtoul(value, &end, 10);
  if (errno || !*value || *end || *value == '-' || !number ||
      number > 1048576) {
    fprintf(stderr, "invalid beat count: %s\n", value);
    exit(EXIT_FAILURE);
  }
  return (size_t)number;
}

int main(int argc, char **argv) {
  const char *root = NULL;
  for (int i = 1; i < argc; ++i) {
    if (!strcmp(argv[i], "--help")) {
      puts("usage: ethernet_switch DIRECTORY [--frame-beats 152] "
           "[--queue-beats 4096] [--trace]");
      return EXIT_SUCCESS;
    }
    if (!strcmp(argv[i], "--trace")) {
      trace_frames = true;
      continue;
    }
    if ((!strcmp(argv[i], "--frame-beats") ||
         !strcmp(argv[i], "--queue-beats")) &&
        i + 1 < argc) {
      bool frame = !strcmp(argv[i], "--frame-beats");
      size_t value = positive_number(argv[++i]);
      if (frame)
        frame_limit = value;
      else
        queue_limit = value;
    } else if (argv[i][0] != '-' && !root) {
      root = argv[i];
    } else {
      fprintf(stderr, "unexpected argument: %s\n", argv[i]);
      return EXIT_FAILURE;
    }
  }
  if (!root || queue_limit < frame_limit) {
    fprintf(stderr, "specify the device directory and a queue limit at least as large "
                    "as the frame limit\n");
    return EXIT_FAILURE;
  }
  root_fd = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
  if (root_fd < 0)
    fatal("open switch directory");
  int lock_fd = openat(root_fd, ".switch.lock",
                       O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
  if (lock_fd < 0 || flock(lock_fd, LOCK_EX | LOCK_NB) < 0)
    fatal("lock switch directory");
  struct sigaction action = {.sa_handler = stop};
  sigemptyset(&action.sa_mask);
  if (sigaction(SIGINT, &action, NULL) || sigaction(SIGTERM, &action, NULL))
    fatal("install shutdown handler");
  action.sa_handler = SIG_IGN;
  if (sigaction(SIGPIPE, &action, NULL))
    fatal("ignore SIGPIPE");
  for (unsigned i = 0; i < MAX_PORTS; ++i)
    ports[i].in_fd = ports[i].out_fd = -1;
  uint64_t next_scan = 0;
  unsigned cursor = 0;
  fprintf(stderr,
          "switch ready, directory=%s frame_beats=%zu queue_beats=%zu "
          "max_ports=%d\n",
          root, frame_limit, queue_limit, MAX_PORTS);
  while (!stopping) {
    uint64_t now = milliseconds();
    if (now >= next_scan) {
      discover();
      next_scan = now + DISCOVERY_MS;
    }
    bool progress = false;
    unsigned first = MAX_PORTS;
    for (unsigned offset = 0; offset < MAX_PORTS && !stopping; ++offset) {
      unsigned i = (cursor + offset) % MAX_PORTS;
      if (!ports[i].present || ports[i].failed)
        continue;
      if (first == MAX_PORTS)
        first = i;
      progress |= transmit_frame(i);
      if (!ports[i].failed)
        progress |= receive_frame(i);
    }
    if (first != MAX_PORTS)
      cursor = (first + 1) % MAX_PORTS;
    if (!progress)
      poll(NULL, 0, 1);
  }
  for (unsigned i = 0; i < MAX_PORTS; ++i)
    clear_port(i);
  close(lock_fd);
  close(root_fd);
  fprintf(stderr,
          "switch stopped, received=%" PRIu64 " delivered=%" PRIu64 " flooded=%" PRIu64
          " dropped=%" PRIu64 "\n",
          received_frames, delivered_frames, flooded_frames, dropped_frames);
  return EXIT_SUCCESS;
}
