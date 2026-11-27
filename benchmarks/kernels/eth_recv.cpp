#include "common.hpp"

using namespace ethernet_flow_test;

namespace {

// Frame end information handed to the accounting one cycle later.
struct FrameEnd {
  bool fire = false;
  bool valid = false;
  bool length_error = false;
  unsigned sequence = 0;
  unsigned source = 0;
  unsigned expected = 0;
};

// Loss increment of one frame applied one cycle later.
struct Deferred {
  bool lost = false;
  unsigned gap = 0;
  unsigned expected = 0;
};

struct Accounting {
  unsigned next_sequence[MAX_SOURCES];
  unsigned header_errors = 0, length_errors = 0, lost = 0, reordered = 0, first_lost = NO_SEQUENCE;
  ap_uint<MAX_SOURCES> sources = 0;
};

// Advances the per source sequence state and leaves the loss increment for the next cycle.
void account(Accounting &acc, const FrameEnd &end, Deferred &deferred) {
#pragma HLS INLINE
  if (!end.fire) return;
  if (!end.valid) {
    acc.header_errors++;
    return;
  }
  if (end.length_error) acc.length_errors++;
  acc.sources |= ap_uint<MAX_SOURCES>(1) << end.source;
  const bool equal = end.sequence == end.expected;
  const bool ahead = end.sequence > end.expected;
  for (unsigned i = 0; i < MAX_SOURCES; i++) {
#pragma HLS UNROLL
    if (end.source == i && (equal || ahead)) acc.next_sequence[i] = end.sequence + 1;
  }
  if (!equal && !ahead) acc.reordered++;
  deferred.lost = ahead;
  deferred.gap = end.sequence - end.expected;
  deferred.expected = end.expected;
}

void apply(Accounting &acc, const Deferred &deferred) {
#pragma HLS INLINE
  if (deferred.lost) {
    acc.lost += deferred.gap;
    if (acc.first_lost == NO_SEQUENCE) acc.first_lost = deferred.expected;
  }
}

} // namespace

extern "C" {

// Receives frames until the expected count arrives or the stream stays idle, checking
// addresses, headers, lengths, per source sequence numbers and the payload pattern.
// A read interval above one reads at most one beat in that many cycles, so the receiver falls behind the link.
// Every message_frames accepted frames form a message whose last frame carries last_frame_bytes, the others packet_size bytes.
// ack_mode loopback or pair acknowledges the last frame of every message to the send kernel of the same or the other port.
// Accepted frames with the error mark of EthernetFlow at their last beat count as marked.
// A nonzero second group address accepts another multicast stream with its own source sequence.
void eth_recv(hls::stream<axis_word_t> &rx_axis, data_t *capture_mem, unsigned *status, unsigned local_mac_hi,
              unsigned local_mac_lo, unsigned group_mac_hi, unsigned group_mac_lo, unsigned ethertype,
              unsigned packet_size, unsigned expected_frames, unsigned capture_beats, unsigned idle_timeout_cycles,
              unsigned pattern_seed, unsigned read_interval, unsigned ack_mode, unsigned message_frames,
              unsigned last_frame_bytes, hls::stream<ack_word_t> &loopback_ack, hls::stream<ack_word_t> &pair_ack,
              unsigned second_group_mac_hi, unsigned second_group_mac_lo) {
#pragma HLS INTERFACE axis port = rx_axis
#pragma HLS INTERFACE axis port = loopback_ack
#pragma HLS INTERFACE axis port = pair_ack
#ifndef ETHERNET_FLOW_TAPASCO
#pragma HLS INTERFACE m_axi port = capture_mem offset = slave bundle = gmem0
#pragma HLS INTERFACE m_axi port = status offset = slave bundle = gmem1
#pragma HLS INTERFACE s_axilite port = local_mac_hi
#pragma HLS INTERFACE s_axilite port = local_mac_lo
#pragma HLS INTERFACE s_axilite port = group_mac_hi
#pragma HLS INTERFACE s_axilite port = group_mac_lo
#pragma HLS INTERFACE s_axilite port = ethertype
#pragma HLS INTERFACE s_axilite port = packet_size
#pragma HLS INTERFACE s_axilite port = expected_frames
#pragma HLS INTERFACE s_axilite port = capture_beats
#pragma HLS INTERFACE s_axilite port = idle_timeout_cycles
#pragma HLS INTERFACE s_axilite port = pattern_seed
#pragma HLS INTERFACE s_axilite port = read_interval
#pragma HLS INTERFACE s_axilite port = ack_mode
#pragma HLS INTERFACE s_axilite port = message_frames
#pragma HLS INTERFACE s_axilite port = last_frame_bytes
#pragma HLS INTERFACE s_axilite port = second_group_mac_hi
#pragma HLS INTERFACE s_axilite port = second_group_mac_lo
#pragma HLS INTERFACE s_axilite port = return
#endif

  // A frame below 60 bytes arrives padded to 60 bytes.
  const unsigned message_length = message_frames > 1 ? message_frames : 1;
  const unsigned body_bytes = packet_size < PADDED_FRAME_BYTES ? PADDED_FRAME_BYTES : packet_size;
  const unsigned body_beats = (body_bytes + DATA_WIDTH_BYTES - 1) / DATA_WIDTH_BYTES;
  const keep_t body_last_keep = keep_for_bytes(body_bytes - (body_beats - 1) * DATA_WIDTH_BYTES);
  const unsigned tail_bytes = last_frame_bytes < PADDED_FRAME_BYTES ? PADDED_FRAME_BYTES : last_frame_bytes;
  const unsigned tail_beats = (tail_bytes + DATA_WIDTH_BYTES - 1) / DATA_WIDTH_BYTES;
  const keep_t tail_last_keep = keep_for_bytes(tail_bytes - (tail_beats - 1) * DATA_WIDTH_BYTES);
  const keep_t full_keep = ~keep_t(0);
  const ap_uint<48> local_mac = mac_address(local_mac_hi, local_mac_lo);
  const ap_uint<48> group_mac = mac_address(group_mac_hi, group_mac_lo);
  const ap_uint<48> second_group_mac = mac_address(second_group_mac_hi, second_group_mac_lo);
  const ap_uint<48> broadcast_mac = ~ap_uint<48>(0);
  // The first beat carries the Ethernet and benchmark headers in front of the pattern, the padding of a short frame is no pattern.
  // One mask serves both frame sizes of a message, so it ends at the shorter one.
  const unsigned pattern_bytes = packet_size < last_frame_bytes ? packet_size : last_frame_bytes;
  const data_t first_beat_mask = ~byte_mask(keep_for_bytes(PAYLOAD_OFFSET)) & byte_mask(keep_for_bytes(pattern_bytes));
  const unsigned capture_limit = capture_beats < CAPTURE_BEATS ? capture_beats : CAPTURE_BEATS;

  Accounting acc;
#pragma HLS ARRAY_PARTITION variable = acc.next_sequence complete
  for (unsigned i = 0; i < MAX_SOURCES; i++) {
#pragma HLS UNROLL
    acc.next_sequence[i] = 0;
  }
  data_t capture[CAPTURE_BEATS];

  unsigned frames = 0, foreign = 0, payload_errors = 0, captured = 0, idle = 0, wait = 0, marked = 0;
  const unsigned read_gap = read_interval > 1 ? read_interval - 1 : 0;
  ap_uint<64> beats = 0, bytes = 0, cycle = 0, first_cycle = 0, last_cycle = 0;
  unsigned beat_in_frame = 0, frame_sequence = 0, frame_source = 0;
  bool frame_accepted = false, frame_valid = false, frame_length_error = false;
  // The shape of the next accepted frame changes at the end of an accepted frame, so the beat checks only read registers.
  // The tail flag marks the last frame of a message, remaining counts the frames left in the message including the current one.
  unsigned remaining = message_length;
  bool tail = message_length == 1;
  unsigned expected_size = tail ? last_frame_bytes : packet_size;
  unsigned expected_beats = tail ? tail_beats : body_beats;
  keep_t expected_last_keep = tail ? tail_last_keep : body_last_keep;
  FrameEnd end;
  Deferred deferred;
  unsigned frames_before = 0, idle_before = 0;
  bool stop = false, reached = false, expired = false;

recv_loop:
  while (!stop) {
#pragma HLS PIPELINE II = 1
    // The exit flags trail the counters by two iterations, so the loop ends a few cycles after its condition holds.
    stop = reached || expired;
    reached = expected_frames != 0 && frames_before == expected_frames;
    expired = idle_before >= idle_timeout_cycles;
    frames_before = frames;
    idle_before = idle;
    if (!stop) {
      apply(acc, deferred);
      deferred = Deferred();
      account(acc, end, deferred);
      end.fire = false;
      axis_word_t word;
      const bool ready = wait == 0;
      if (!ready) wait--;
      if (ready && rx_axis.read_nb(word)) {
        wait = read_gap;
        idle = 0;
        if (beats == 0) first_cycle = cycle;
        last_cycle = cycle;
        beats++;
        const keep_t keep = word.last ? keep_t(word.keep) : full_keep;
        bytes += keep_bytes(keep);

        bool accepted = frame_accepted, valid = frame_valid, length_error = frame_length_error;
        unsigned sequence = frame_sequence, source = frame_source;
        if (beat_in_frame == 0) {
          const ap_uint<48> dst = ethernet_flow::get_destination(word.data);
          accepted = (dst == local_mac || dst == group_mac || dst == broadcast_mac ||
                      (second_group_mac != 0 && dst == second_group_mac)) &&
                     ethernet_flow::get_ethertype(word.data) == ap_uint<16>(ethertype);
          sequence = get_lane(word.data, HDR_SEQUENCE);
          source = get_lane(word.data, HDR_SOURCE);
          valid = accepted && get_lane(word.data, HDR_MAGIC) == MAGIC &&
                  get_lane(word.data, HDR_SIZE) == expected_size && source < MAX_SOURCES &&
                  keep.bit(PAYLOAD_OFFSET - 1);
          length_error = false;
        }
        if (accepted) {
          const data_t expected = pattern_beat(pattern_seed, sequence, beat_in_frame);
          const data_t mask = byte_mask(keep) & (beat_in_frame == 0 ? first_beat_mask : ~data_t(0));
          if (valid && ((word.data ^ expected) & mask) != 0) payload_errors++;
          if (captured < capture_limit) {
            capture[captured] = word.data;
            captured++;
          }
          if (word.last ? (beat_in_frame + 1 != expected_beats || keep != expected_last_keep)
                        : (beat_in_frame + 1 >= expected_beats))
            length_error = true;
        }
        if (word.last) {
          if (accepted) {
            frames++;
            if (word.user) marked++;
            // A full stream drops the acknowledgement, so a sender that does not wait for it cannot stall the receiver.
            ack_word_t ack;
            ack.data = 0;
            ack.keep = 1;
            ack.strb = 1;
            ack.last = 1;
            if (tail && ack_mode == ACK_LOOPBACK) loopback_ack.write_nb(ack);
            if (tail && ack_mode == ACK_PAIR) pair_ack.write_nb(ack);
            const bool next_tail = tail ? message_length == 1 : remaining == 2;
            remaining = tail ? message_length : remaining - 1;
            tail = next_tail;
            expected_size = next_tail ? last_frame_bytes : packet_size;
            expected_beats = next_tail ? tail_beats : body_beats;
            expected_last_keep = next_tail ? tail_last_keep : body_last_keep;
          } else {
            foreign++;
          }
          end.fire = accepted;
          end.valid = valid;
          end.length_error = length_error;
          end.sequence = sequence;
          end.source = source;
          end.expected = acc.next_sequence[source & (MAX_SOURCES - 1)];
          beat_in_frame = 0;
        } else {
          beat_in_frame++;
        }
        frame_accepted = accepted;
        frame_valid = valid;
        frame_length_error = length_error;
        frame_sequence = sequence;
        frame_source = source;
      } else {
        idle++;
      }
      cycle++;
    }
  }
  const bool timed_out = !reached;
  apply(acc, deferred);
  deferred = Deferred();
  account(acc, end, deferred);
  apply(acc, deferred);
  if (beat_in_frame != 0) acc.length_errors++;

capture_loop:
  for (unsigned i = 0; i < captured; i++) {
#pragma HLS PIPELINE II = 1
    capture_mem[i] = capture[i];
  }

  status[RX_FRAMES] = frames;
  status[RX_BEATS_LO] = beats.range(31, 0);
  status[RX_BEATS_HI] = beats.range(63, 32);
  status[RX_BYTES_LO] = bytes.range(31, 0);
  status[RX_BYTES_HI] = bytes.range(63, 32);
  status[RX_FOREIGN] = foreign;
  status[RX_HEADER_ERRORS] = acc.header_errors;
  status[RX_PAYLOAD_ERRORS] = payload_errors;
  status[RX_LENGTH_ERRORS] = acc.length_errors;
  status[RX_LOST] = acc.lost;
  status[RX_REORDERED] = acc.reordered;
  status[RX_FIRST_LOST] = acc.first_lost;
  status[RX_FIRST_CYCLE_LO] = first_cycle.range(31, 0);
  status[RX_FIRST_CYCLE_HI] = first_cycle.range(63, 32);
  status[RX_LAST_CYCLE_LO] = last_cycle.range(31, 0);
  status[RX_LAST_CYCLE_HI] = last_cycle.range(63, 32);
  status[RX_TOTAL_CYCLES_LO] = cycle.range(31, 0);
  status[RX_TOTAL_CYCLES_HI] = cycle.range(63, 32);
  status[RX_IDLE_TIMEOUT] = timed_out ? 1u : 0u;
  status[RX_SOURCES] = acc.sources;
  status[RX_CAPTURED_BEATS] = captured;
  status[RX_MARKED] = marked;
status_loop:
  for (unsigned i = RX_MARKED + 1; i < RX_WORDS; i++) {
#pragma HLS PIPELINE II = 1
    status[i] = 0;
  }
}
}
