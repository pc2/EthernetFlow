#include "common.hpp"

using namespace ethernet_flow_test;

namespace {

// Internal beats carry no AXI sideband.
struct beat_t {
  data_t data;
  keep_t keep;
  bool last;
};

// Produces every beat of every frame into an internal stream, one beat per cycle.
// With gap_frames above zero it pauses for gap_cycles cycles after every gap_frames frames, so the TX FIFO runs empty
// and the next frame starts into an empty FIFO.
void generate(hls::stream<beat_t> &words, unsigned dst_mac_hi, unsigned dst_mac_lo, unsigned src_mac_hi,
              unsigned src_mac_lo, unsigned ethertype, unsigned packet_size, unsigned frames, unsigned source_id,
              unsigned pattern_seed, unsigned gap_frames, unsigned gap_cycles) {
  const unsigned beats_per_frame = (packet_size + DATA_WIDTH_BYTES - 1) / DATA_WIDTH_BYTES;
  const unsigned last_bytes = packet_size - (beats_per_frame - 1) * DATA_WIDTH_BYTES;
  const keep_t full_keep = ~keep_t(0);
  const keep_t last_keep = keep_for_bytes(last_bytes);

  data_t header = 0;
  put_mac(header, 0, mac_address(dst_mac_hi, dst_mac_lo));
  put_mac(header, 6, mac_address(src_mac_hi, src_mac_lo));
  put_ethertype(header, ethertype);
  put_lane(header, HDR_MAGIC, MAGIC);
  put_lane(header, HDR_SIZE, packet_size);
  put_lane(header, HDR_SOURCE, source_id);

  unsigned sequence = 0, beat = 0, since_gap = 0, idle = 0;
generate_loop:
  while (sequence != frames) {
#pragma HLS PIPELINE II = 1
    if (idle != 0) {
      idle--;
    } else {
      const bool last = beat + 1 == beats_per_frame;
      data_t data = pattern_beat(pattern_seed, sequence, beat);
      if (beat == 0) {
        data.range(PAYLOAD_OFFSET * 8 - 1, 0) = header.range(PAYLOAD_OFFSET * 8 - 1, 0);
        put_lane(data, HDR_SEQUENCE, sequence);
      }
      beat_t beat_word;
      beat_word.data = data;
      beat_word.keep = last ? last_keep : full_keep;
      beat_word.last = last;
      words.write(beat_word);
      if (last) {
        beat = 0;
        sequence++;
        if (gap_frames != 0 && ++since_gap == gap_frames) {
          since_gap = 0;
          idle = gap_cycles;
        }
      } else {
        beat++;
      }
    }
  }
}

// Forwards the beats to the CMAC and counts the cycles in which the CMAC withholds ready.
void forward(hls::stream<beat_t> &words, hls::stream<axis_word_t> &tx_axis, unsigned *status, unsigned frames) {
  ap_uint<64> cycle = 0, stall_cycles = 0, first_cycle = 0, last_cycle = 0, sent_beats = 0;
  unsigned sent_frames = 0;
  bool pending = false, stop = false, complete = false;
  beat_t beat_word;

forward_loop:
  while (!stop) {
#pragma HLS PIPELINE II = 1
    // The exit flag comes from the previous iteration, the extra iteration finds an empty stream.
    stop = complete;
    complete = sent_frames == frames;
    if (!stop) {
      if (!pending) pending = words.read_nb(beat_word);
      if (pending) {
        axis_word_t word;
        word.data = beat_word.data;
        word.keep = beat_word.keep;
        word.strb = beat_word.keep;
        word.last = beat_word.last;
        if (tx_axis.write_nb(word)) {
          pending = false;
          if (sent_beats == 0) first_cycle = cycle;
          last_cycle = cycle;
          sent_beats++;
          if (beat_word.last) sent_frames++;
        } else {
          stall_cycles++;
        }
      }
      cycle++;
    }
  }

  status[TX_FRAMES] = sent_frames;
  status[TX_BEATS_LO] = sent_beats.range(31, 0);
  status[TX_BEATS_HI] = sent_beats.range(63, 32);
  status[TX_STALL_CYCLES_LO] = stall_cycles.range(31, 0);
  status[TX_STALL_CYCLES_HI] = stall_cycles.range(63, 32);
  status[TX_FIRST_CYCLE_LO] = first_cycle.range(31, 0);
  status[TX_FIRST_CYCLE_HI] = first_cycle.range(63, 32);
  status[TX_LAST_CYCLE_LO] = last_cycle.range(31, 0);
  status[TX_LAST_CYCLE_HI] = last_cycle.range(63, 32);
  status[TX_TOTAL_CYCLES_LO] = cycle.range(31, 0);
  status[TX_TOTAL_CYCLES_HI] = cycle.range(63, 32);
status_loop:
  for (unsigned i = TX_TOTAL_CYCLES_HI + 1; i < TX_WORDS; i++) {
#pragma HLS PIPELINE II = 1
    status[i] = 0;
  }
}

} // namespace

extern "C" {

// Sends frames of pattern payload with a sequence number, counting beats, stalls and cycles.
// gap_frames above zero pauses for gap_cycles idle cycles after every gap_frames frames.
void eth_send(hls::stream<axis_word_t> &tx_axis, unsigned *status, unsigned dst_mac_hi, unsigned dst_mac_lo,
              unsigned src_mac_hi, unsigned src_mac_lo, unsigned ethertype, unsigned packet_size, unsigned frames,
              unsigned source_id, unsigned pattern_seed, unsigned gap_frames, unsigned gap_cycles) {
#pragma HLS INTERFACE axis port = tx_axis
#pragma HLS INTERFACE m_axi port = status offset = slave bundle = gmem
#pragma HLS INTERFACE s_axilite port = dst_mac_hi
#pragma HLS INTERFACE s_axilite port = dst_mac_lo
#pragma HLS INTERFACE s_axilite port = src_mac_hi
#pragma HLS INTERFACE s_axilite port = src_mac_lo
#pragma HLS INTERFACE s_axilite port = ethertype
#pragma HLS INTERFACE s_axilite port = packet_size
#pragma HLS INTERFACE s_axilite port = frames
#pragma HLS INTERFACE s_axilite port = source_id
#pragma HLS INTERFACE s_axilite port = pattern_seed
#pragma HLS INTERFACE s_axilite port = gap_frames
#pragma HLS INTERFACE s_axilite port = gap_cycles
#pragma HLS INTERFACE s_axilite port = return
#pragma HLS DATAFLOW

  hls::stream<beat_t> words("words");
#pragma HLS STREAM variable = words depth = 32
  generate(words, dst_mac_hi, dst_mac_lo, src_mac_hi, src_mac_lo, ethertype, packet_size, frames, source_id,
           pattern_seed, gap_frames, gap_cycles);
  forward(words, tx_axis, status, frames);
}
}
