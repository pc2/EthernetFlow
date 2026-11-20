#pragma once

#include <ap_axi_sdata.h>
#include <ap_int.h>
#include <hls_stream.h>

#include "protocol.hpp"

constexpr int DATA_WIDTH = 512;
constexpr int DATA_WIDTH_BYTES = DATA_WIDTH / 8;
constexpr int LANES = DATA_WIDTH / 32;

// The user bit carries the error mark of EthernetFlow at the last beat of a frame.
using axis_word_t = ap_axiu<DATA_WIDTH, 1, 0, 0>;
// One acknowledgement per message, the data carries nothing.
using ack_word_t = ap_axiu<8, 0, 0, 0>;
using data_t = ap_uint<DATA_WIDTH>;
using keep_t = ap_uint<DATA_WIDTH_BYTES>;

inline ap_uint<48> mac_address(unsigned hi, unsigned lo) {
  return (ap_uint<48>(hi & 0xffffu) << 32) | ap_uint<48>(lo);
}

// Ethernet fields are big endian on the wire, byte zero is the lowest byte of a beat.
inline void put_mac(data_t &word, int offset, ap_uint<48> mac) {
  for (int i = 0; i < 6; i++) {
#pragma HLS UNROLL
    word.range((offset + i) * 8 + 7, (offset + i) * 8) = mac.range((5 - i) * 8 + 7, (5 - i) * 8);
  }
}

inline ap_uint<48> get_mac(const data_t &word, int offset) {
  ap_uint<48> mac;
  for (int i = 0; i < 6; i++) {
#pragma HLS UNROLL
    mac.range((5 - i) * 8 + 7, (5 - i) * 8) = word.range((offset + i) * 8 + 7, (offset + i) * 8);
  }
  return mac;
}

inline void put_ethertype(data_t &word, ap_uint<16> ethertype) {
  word.range(12 * 8 + 7, 12 * 8) = ethertype.range(15, 8);
  word.range(13 * 8 + 7, 13 * 8) = ethertype.range(7, 0);
}

inline ap_uint<16> get_ethertype(const data_t &word) {
  ap_uint<16> ethertype;
  ethertype.range(15, 8) = word.range(12 * 8 + 7, 12 * 8);
  ethertype.range(7, 0) = word.range(13 * 8 + 7, 13 * 8);
  return ethertype;
}

// Benchmark header words and payload lanes are little endian 32 bit values.
inline void put_lane(data_t &word, int lane, ap_uint<32> value) {
  word.range(lane * 32 + 31, lane * 32) = value;
}

inline ap_uint<32> get_lane(const data_t &word, int lane) {
  return word.range(lane * 32 + 31, lane * 32);
}

inline keep_t keep_for_bytes(unsigned valid_bytes) {
  keep_t keep = 0;
  for (int i = 0; i < DATA_WIDTH_BYTES; i++) {
#pragma HLS UNROLL
    keep.bit(i) = i < int(valid_bytes);
  }
  return keep;
}

// Valid bytes start at byte zero, so the count follows from the leading zeros of the keep mask.
inline unsigned count_keep(keep_t keep) {
#pragma HLS INLINE
  return DATA_WIDTH_BYTES - keep.countLeadingZeros();
}

inline data_t byte_mask(keep_t keep) {
  data_t mask;
  for (int i = 0; i < DATA_WIDTH_BYTES; i++) {
#pragma HLS UNROLL
    mask.range(i * 8 + 7, i * 8) = keep.bit(i) ? 0xff : 0x00;
  }
  return mask;
}

// The sequence and beat terms are shared by all lanes, each lane adds its own constant.
inline ap_uint<32> mix(ap_uint<32> value) {
#pragma HLS INLINE
  return value ^ (value << 13) ^ (value >> 17) ^ (value << 5);
}

inline data_t pattern_beat(unsigned seed, unsigned sequence, unsigned beat) {
#pragma HLS INLINE
  const ap_uint<32> sequence_term = mix(sequence);
  const ap_uint<32> beat_mixed = mix(beat);
  const ap_uint<32> beat_term = (beat_mixed << 16) | (beat_mixed >> 16);
  data_t word;
  for (int lane = 0; lane < LANES; lane++) {
#pragma HLS UNROLL
    const ap_uint<32> lane_term = ap_uint<32>((lane + 1u) * 0xC2B2AE3Du);
    put_lane(word, lane, sequence_term ^ beat_term ^ lane_term ^ ap_uint<32>(seed));
  }
  return word;
}
