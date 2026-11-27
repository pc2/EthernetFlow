#pragma once

#include <EthernetFlowFrame.hpp>
#include <ap_axi_sdata.h>
#include <ap_int.h>
#include <hls_stream.h>

#include "protocol.hpp"

constexpr int DATA_WIDTH = ETHERNET_FLOW_TEST_DATA_WIDTH;
constexpr int DATA_WIDTH_BYTES = DATA_WIDTH / 8;
constexpr int LANES = DATA_WIDTH / 32;

using axis_word_t = ethernet_flow::basic_stream_word<DATA_WIDTH>;
// One acknowledgement per message, the data carries nothing.
using ack_word_t = ap_axiu<8, 0, 0, 0>;
using data_t = ap_uint<DATA_WIDTH>;
using keep_t = ap_uint<DATA_WIDTH_BYTES>;

inline ap_uint<48> mac_address(unsigned hi, unsigned lo) {
  return (ap_uint<48>(hi & 0xffffu) << 32) | ap_uint<48>(lo);
}

// Benchmark header words and payload lanes are lanes of the library.
using ethernet_flow::byte_mask;
using ethernet_flow::get_lane;
using ethernet_flow::keep_bytes;
using ethernet_flow::put_lane;

inline keep_t keep_for_bytes(unsigned bytes) {
  return ethernet_flow::keep_for_bytes<DATA_WIDTH>(bytes);
}

// The sequence term is shared by every lane and each 64 byte block shares one position term.
inline ap_uint<32> mix(ap_uint<32> value) {
#pragma HLS INLINE
  return value ^ (value << 13) ^ (value >> 17) ^ (value << 5);
}

inline data_t pattern_beat(unsigned seed, unsigned sequence, unsigned beat) {
#pragma HLS INLINE
  const ap_uint<32> sequence_term = mix(sequence);
  data_t word;
  for (unsigned block = 0; block < DATA_WIDTH_BYTES / ethernet_flow_test::PATTERN_BYTES; block++) {
#pragma HLS UNROLL
    const ap_uint<32> beat_mixed = mix(beat * (DATA_WIDTH_BYTES / ethernet_flow_test::PATTERN_BYTES) + block);
    const ap_uint<32> beat_term = (beat_mixed << 16) | (beat_mixed >> 16);
    for (unsigned lane = 0; lane < ethernet_flow_test::PATTERN_LANES; lane++) {
#pragma HLS UNROLL
      const ap_uint<32> lane_term = ap_uint<32>((lane + 1u) * 0xC2B2AE3Du);
      put_lane(word, block * ethernet_flow_test::PATTERN_LANES + lane,
               sequence_term ^ beat_term ^ lane_term ^ ap_uint<32>(seed));
    }
  }
  return word;
}
