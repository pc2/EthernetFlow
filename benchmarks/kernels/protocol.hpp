#pragma once
// Frame layout and kernel status words shared by the HLS kernels and the host.
#include <cstdint>

#ifndef ETHERNET_FLOW_TEST_DATA_WIDTH
#define ETHERNET_FLOW_TEST_DATA_WIDTH 512
#endif

namespace ethernet_flow_test {

static_assert(ETHERNET_FLOW_TEST_DATA_WIDTH == 512 || ETHERNET_FLOW_TEST_DATA_WIDTH == 1024,
              "The benchmark stream must carry 512 or 1024 bits.");
constexpr unsigned DATA_BYTES = ETHERNET_FLOW_TEST_DATA_WIDTH / 8;
constexpr unsigned PATTERN_BYTES = 64;
constexpr unsigned PATTERN_LANES = PATTERN_BYTES / 4;
constexpr unsigned ETH_HEADER_BYTES = 14;
// The benchmark header occupies lanes four to seven of the first beat, bytes 14 and 15 stay zero.
constexpr unsigned BENCH_HEADER_OFFSET = 16;
constexpr unsigned PAYLOAD_OFFSET = 32;
// A frame holds at least the benchmark header, EthernetFlow pads frames below 60 bytes with zero bytes.
constexpr unsigned MIN_FRAME_BYTES = PAYLOAD_OFFSET;
constexpr unsigned PADDED_FRAME_BYTES = 60;
constexpr unsigned MAX_FRAME_BYTES = 16384;
constexpr unsigned MAX_SOURCES = 16;
constexpr unsigned CAPTURE_BEATS = 512;
constexpr uint32_t MAGIC = 0x45465454u;

// 32 bit little endian lanes of the first beat.
enum BenchHeader : unsigned { HDR_MAGIC = 4, HDR_SEQUENCE = 5, HDR_SIZE = 6, HDR_SOURCE = 7 };

// The receive kernel acknowledges the last frame of every message to the send kernel of the same port or of the other port of its card.
// The sender then times each message from the first beat of its first frame to the acknowledgement on one clock.
enum AckMode : unsigned { ACK_NONE = 0, ACK_LOOPBACK = 1, ACK_PAIR = 2 };

enum SendStatus : unsigned {
  TX_FRAMES = 0,
  TX_BEATS_LO,
  TX_BEATS_HI,
  TX_STALL_CYCLES_LO,
  TX_STALL_CYCLES_HI,
  TX_FIRST_CYCLE_LO,
  TX_FIRST_CYCLE_HI,
  TX_LAST_CYCLE_LO,
  TX_LAST_CYCLE_HI,
  TX_TOTAL_CYCLES_LO,
  TX_TOTAL_CYCLES_HI,
  TX_ACKS,
  TX_ACK_TIMEOUT,
  TX_LATENCY_MIN,
  TX_LATENCY_MAX,
  TX_LATENCY_SUM_LO,
  TX_LATENCY_SUM_HI,
  TX_WORDS = 32
};

enum RecvStatus : unsigned {
  RX_FRAMES = 0,
  RX_BEATS_LO,
  RX_BEATS_HI,
  RX_BYTES_LO,
  RX_BYTES_HI,
  RX_FOREIGN,
  RX_HEADER_ERRORS,
  RX_PAYLOAD_ERRORS,
  RX_LENGTH_ERRORS,
  RX_LOST,
  RX_REORDERED,
  RX_FIRST_LOST,
  RX_FIRST_CYCLE_LO,
  RX_FIRST_CYCLE_HI,
  RX_LAST_CYCLE_LO,
  RX_LAST_CYCLE_HI,
  RX_TOTAL_CYCLES_LO,
  RX_TOTAL_CYCLES_HI,
  RX_IDLE_TIMEOUT,
  RX_SOURCES,
  RX_CAPTURED_BEATS,
  RX_MARKED,
  RX_WORDS = 32
};

constexpr uint32_t NO_SEQUENCE = 0xffffffffu;

// Every payload lane is a function of the frame sequence and its position within 64 byte blocks.
// The pattern on the wire is independent of the stream width.
// Shifts and xors keep the pattern logic off the multipliers and short in the receive path.
inline uint32_t mix(uint32_t value) {
  return value ^ (value << 13) ^ (value >> 17) ^ (value << 5);
}

inline uint32_t pattern_word(uint32_t seed, uint32_t sequence, uint32_t beat, uint32_t lane) {
  const uint32_t block = beat * (DATA_BYTES / PATTERN_BYTES) + lane / PATTERN_LANES;
  const uint32_t beat_term = mix(block);
  return mix(sequence) ^ ((beat_term << 16) | (beat_term >> 16)) ^
         ((lane % PATTERN_LANES + 1u) * 0xC2B2AE3Du) ^ seed;
}

} // namespace ethernet_flow_test
