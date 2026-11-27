// C simulation of the sender and receiver kernels with injected faults.
#include <array>
#include <cstdio>
#include <cstdlib>
#include <vector>

#include "common.hpp"

extern "C" {
void eth_send(hls::stream<axis_word_t> &tx_axis, unsigned *status, unsigned dst_mac_hi, unsigned dst_mac_lo,
              unsigned src_mac_hi, unsigned src_mac_lo, unsigned ethertype, unsigned packet_size, unsigned frames,
              unsigned source_id, unsigned pattern_seed, unsigned gap_frames, unsigned gap_cycles, unsigned ack_mode,
              unsigned ack_timeout_cycles, unsigned message_frames, unsigned last_frame_bytes,
              hls::stream<ack_word_t> &loopback_ack, hls::stream<ack_word_t> &pair_ack);
void eth_recv(hls::stream<axis_word_t> &rx_axis, data_t *capture_mem, unsigned *status, unsigned local_mac_hi,
              unsigned local_mac_lo, unsigned group_mac_hi, unsigned group_mac_lo, unsigned ethertype,
              unsigned packet_size, unsigned expected_frames, unsigned capture_beats, unsigned idle_timeout_cycles,
              unsigned pattern_seed, unsigned read_interval, unsigned ack_mode, unsigned message_frames,
              unsigned last_frame_bytes, hls::stream<ack_word_t> &loopback_ack, hls::stream<ack_word_t> &pair_ack,
              unsigned second_group_mac_hi, unsigned second_group_mac_lo);
}

using namespace ethernet_flow_test;

namespace {

constexpr unsigned ETHERTYPE = 0x88B5, SEED = 0x5EED0000u, IDLE = 64;
constexpr unsigned LOCAL_HI = 0x0200, LOCAL_LO = 1, GROUP_HI = 0x0300, GROUP_LO = 1;
using Frame = std::vector<axis_word_t>;
int failures = 0;

void check(bool condition, const char *test, const char *detail) {
  if (!condition) {
    std::printf("FAIL %s: %s\n", test, detail);
    failures++;
  }
}

std::vector<Frame> frames_on(hls::stream<axis_word_t> &stream) {
  std::vector<Frame> result;
  Frame frame;
  while (!stream.empty()) {
    axis_word_t word = stream.read();
    frame.push_back(word);
    if (word.last) {
      result.push_back(frame);
      frame.clear();
    }
  }
  return result;
}

// Every message_frames frames form a message whose last frame carries last_bytes, zero keeps it at size.
std::vector<Frame> send(unsigned size, unsigned frames, unsigned source, unsigned dst_hi = LOCAL_HI,
                        unsigned dst_lo = LOCAL_LO, unsigned gap_frames = 0, unsigned gap_cycles = 0,
                        unsigned message_frames = 1, unsigned last_bytes = 0) {
  hls::stream<axis_word_t> stream;
  hls::stream<ack_word_t> loopback_ack, pair_ack;
  unsigned status[TX_WORDS] = {};
  eth_send(stream, status, dst_hi, dst_lo, 0x0200, source + 1, ETHERTYPE, size, frames, source, SEED, gap_frames,
           gap_cycles, ACK_NONE, 0, message_frames, last_bytes ? last_bytes : size, loopback_ack, pair_ack);
  check(status[TX_FRAMES] == frames && status[TX_STALL_CYCLES_LO] == 0, "send", "frame count or stalls");
  check(status[TX_ACKS] == 0 && status[TX_ACK_TIMEOUT] == 0, "send", "acknowledgements without acknowledged mode");
  std::vector<Frame> result = frames_on(stream);
  check(result.size() == frames, "send", "frames on the stream");
  return result;
}

// The acknowledgements arrive before the sender starts, so every message is acknowledged right after its last beat.
std::array<unsigned, TX_WORDS> send_acknowledged(unsigned size, unsigned frames, unsigned acks, unsigned ack_mode,
                                                 unsigned timeout, std::vector<Frame> &sent,
                                                 unsigned message_frames = 1, unsigned last_bytes = 0) {
  hls::stream<axis_word_t> stream;
  hls::stream<ack_word_t> loopback_ack, pair_ack;
  for (unsigned i = 0; i < acks; i++) {
    ack_word_t ack;
    ack.data = 0;
    ack.last = 1;
    (ack_mode == ACK_LOOPBACK ? loopback_ack : pair_ack).write(ack);
  }
  std::array<unsigned, TX_WORDS> status{};
  eth_send(stream, status.data(), LOCAL_HI, LOCAL_LO, 0x0200, 1, ETHERTYPE, size, frames, 0, SEED, 0, 0, ack_mode,
           timeout, message_frames, last_bytes ? last_bytes : size, loopback_ack, pair_ack);
  sent = frames_on(stream);
  check(loopback_ack.empty() && pair_ack.empty(), "send_acknowledged", "unused acknowledgements");
  return status;
}

struct Received {
  std::array<unsigned, RX_WORDS> status{};
  unsigned loopback_acks = 0;
  unsigned pair_acks = 0;
};

Received receive_acknowledging(const std::vector<Frame> &frames, unsigned size, unsigned expected,
                               unsigned read_interval, unsigned ack_mode, unsigned message_frames = 1,
                               unsigned last_bytes = 0, unsigned second_group_hi = 0, unsigned second_group_lo = 0) {
  hls::stream<axis_word_t> stream;
  hls::stream<ack_word_t> loopback_ack, pair_ack;
  for (const Frame &frame : frames)
    for (const axis_word_t &word : frame) stream.write(word);
  static data_t capture[CAPTURE_BEATS];
  Received received;
  eth_recv(stream, capture, received.status.data(), LOCAL_HI, LOCAL_LO, GROUP_HI, GROUP_LO, ETHERTYPE, size,
           expected, 8, IDLE, SEED, read_interval, ack_mode, message_frames, last_bytes ? last_bytes : size,
           loopback_ack, pair_ack, second_group_hi, second_group_lo);
  for (; !loopback_ack.empty(); loopback_ack.read()) received.loopback_acks++;
  for (; !pair_ack.empty(); pair_ack.read()) received.pair_acks++;
  return received;
}

std::array<unsigned, RX_WORDS> receive(const std::vector<Frame> &frames, unsigned size, unsigned expected,
                                       unsigned read_interval = 1, unsigned second_group_hi = 0,
                                       unsigned second_group_lo = 0) {
  Received received = receive_acknowledging(frames, size, expected, read_interval, ACK_NONE, 1, 0,
                                            second_group_hi, second_group_lo);
  check(received.loopback_acks == 0 && received.pair_acks == 0, "receive", "acknowledgements without acknowledged mode");
  return received.status;
}

void complete_burst_is_counted_without_errors() {
  const char *test = __func__;
  for (unsigned size : {64u, 65u, 127u, 128u, 129u, 255u, 256u, 257u, 1500u, 9000u}) {
    auto frames = send(size, 50, 0);
    auto rx = receive(frames, size, 50);
    const unsigned beats = (size + DATA_BYTES - 1) / DATA_BYTES;
    check(rx[RX_FRAMES] == 50 && rx[RX_BEATS_LO] == 50 * beats && rx[RX_BEATS_HI] == 0, test, "frames and beats");
    check(rx[RX_BYTES_LO] == 50 * size && rx[RX_BYTES_HI] == 0, test, "bytes");
    check(rx[RX_LOST] == 0 && rx[RX_REORDERED] == 0 && rx[RX_HEADER_ERRORS] == 0, test, "sequence");
    check(rx[RX_PAYLOAD_ERRORS] == 0 && rx[RX_LENGTH_ERRORS] == 0 && rx[RX_FOREIGN] == 0, test, "payload");
    check(rx[RX_IDLE_TIMEOUT] == 0 && rx[RX_FIRST_LOST] == NO_SEQUENCE && rx[RX_SOURCES] == 1, test, "exit");
    check(rx[RX_LAST_CYCLE_LO] - rx[RX_FIRST_CYCLE_LO] + 1 == 50 * beats, test, "active cycles");
    check(rx[RX_CAPTURED_BEATS] == 8, test, "captured beats");
  }
}

// EthernetFlow pads a short frame with zero bytes to 60 bytes.
Frame padded(Frame frame) {
  axis_word_t &word = frame.front();
  if (frame.size() != 1 || word.keep.bit(PADDED_FRAME_BYTES - 1)) return frame;
  word.data &= byte_mask(word.keep);
  word.keep = keep_for_bytes(PADDED_FRAME_BYTES);
  return frame;
}

void short_frames_arrive_padded_to_60_bytes_without_errors() {
  const char *test = __func__;
  for (unsigned size : {32u, 33u, 59u, 60u, 63u}) {
    std::vector<Frame> frames;
    for (const Frame &frame : send(size, 50, 0)) frames.push_back(padded(frame));
    auto rx = receive(frames, size, 50);
    const unsigned bytes = size < PADDED_FRAME_BYTES ? PADDED_FRAME_BYTES : size;
    check(rx[RX_FRAMES] == 50 && rx[RX_BEATS_LO] == 50 && rx[RX_BYTES_LO] == 50 * bytes, test, "frames and bytes");
    check(rx[RX_LOST] == 0 && rx[RX_HEADER_ERRORS] == 0, test, "sequence");
    check(rx[RX_PAYLOAD_ERRORS] == 0 && rx[RX_LENGTH_ERRORS] == 0, test, "payload and length");
  }
}

void short_frames_without_padding_are_length_errors() {
  const char *test = __func__;
  auto rx = receive(send(40, 10, 0), 40, 10);
  check(rx[RX_FRAMES] == 10 && rx[RX_LENGTH_ERRORS] == 10 && rx[RX_PAYLOAD_ERRORS] == 0, test, "ten length errors");
}

void gaps_send_the_same_frames() {
  const char *test = __func__;
  for (unsigned size : {64u, 65u, 448u, 449u}) {
    auto continuous = send(size, 50, 0);
    auto gaps = send(size, 50, 0, LOCAL_HI, LOCAL_LO, 16, 64);
    bool same = continuous.size() == gaps.size();
    for (size_t f = 0; same && f < continuous.size(); f++) {
      same = continuous[f].size() == gaps[f].size();
      for (size_t b = 0; same && b < continuous[f].size(); b++)
        same = continuous[f][b].data == gaps[f][b].data && continuous[f][b].keep == gaps[f][b].keep &&
               continuous[f][b].last == gaps[f][b].last;
    }
    check(same, test, "frames");
  }
}

void read_interval_spaces_the_beats_without_errors() {
  const char *test = __func__;
  for (unsigned size : {64u, 1500u}) {
    auto frames = send(size, 20, 0);
    auto rx = receive(frames, size, 20, 4);
    const unsigned beats = 20 * ((size + DATA_BYTES - 1) / DATA_BYTES);
    check(rx[RX_FRAMES] == 20 && rx[RX_BEATS_LO] == beats && rx[RX_BEATS_HI] == 0, test, "frames and beats");
    check(rx[RX_LOST] == 0 && rx[RX_PAYLOAD_ERRORS] == 0 && rx[RX_LENGTH_ERRORS] == 0, test, "errors");
    check(rx[RX_LAST_CYCLE_LO] - rx[RX_FIRST_CYCLE_LO] + 1 == 4 * (beats - 1) + 1, test, "active cycles");
  }
}

void dropped_frames_are_counted_as_lost_with_the_first_sequence() {
  const char *test = __func__;
  auto frames = send(1500, 10, 0);
  frames.erase(frames.begin() + 7);
  frames.erase(frames.begin() + 3);
  auto rx = receive(frames, 1500, 10);
  check(rx[RX_FRAMES] == 8 && rx[RX_LOST] == 2 && rx[RX_FIRST_LOST] == 3, test, "loss accounting");
  check(rx[RX_IDLE_TIMEOUT] == 1 && rx[RX_PAYLOAD_ERRORS] == 0, test, "idle timeout ends the incomplete burst");
}

void corrupted_payload_is_a_payload_error() {
  const char *test = __func__;
  auto frames = send(1500, 10, 0);
  frames[2][1].data.bit(100) = !frames[2][1].data.bit(100);
  auto rx = receive(frames, 1500, 10);
  check(rx[RX_FRAMES] == 10 && rx[RX_PAYLOAD_ERRORS] == 1 && rx[RX_LOST] == 0, test, "one corrupt beat");
}

void corrupted_header_padding_is_ignored_but_header_fields_are_checked() {
  const char *test = __func__;
  auto frames = send(1500, 4, 0);
  frames[1][0].data.bit(14 * 8) = 1;
  frames[3][0].data.range(HDR_MAGIC * 32 + 31, HDR_MAGIC * 32) = 0;
  auto rx = receive(frames, 1500, 4);
  check(rx[RX_FRAMES] == 4 && rx[RX_PAYLOAD_ERRORS] == 0, test, "padding bytes are not payload");
  check(rx[RX_HEADER_ERRORS] == 1 && rx[RX_LOST] == 0, test, "bad magic is a header error");
}

void truncated_and_extended_frames_are_length_errors() {
  const char *test = __func__;
  auto frames = send(1500, 10, 0);
  frames[4].pop_back();
  frames[4].back().last = 1;
  frames[6].push_back(frames[6].back());
  frames[6][frames[6].size() - 2].last = 0;
  auto rx = receive(frames, 1500, 10);
  check(rx[RX_FRAMES] == 10 && rx[RX_LENGTH_ERRORS] == 2 && rx[RX_LOST] == 0, test, "two length errors");
}

void frames_for_other_destinations_are_foreign() {
  const char *test = __func__;
  auto frames = send(1500, 10, 0);
  ethernet_flow::put_destination(frames[5][0].data, mac_address(0x0200, 7));
  ethernet_flow::put_ethertype(frames[8][0].data, 0x0800);
  auto rx = receive(frames, 1500, 10);
  check(rx[RX_FOREIGN] == 2 && rx[RX_FRAMES] == 8 && rx[RX_LOST] == 2, test, "foreign frames are skipped");
}

void group_and_broadcast_destinations_are_accepted() {
  const char *test = __func__;
  auto group = send(256, 5, 0, GROUP_HI, GROUP_LO);
  auto rx = receive(group, 256, 5);
  check(rx[RX_FRAMES] == 5 && rx[RX_FOREIGN] == 0 && rx[RX_LOST] == 0, test, "group multicast");
  auto broadcast = send(64, 5, 0, 0xffff, 0xffffffffu);
  rx = receive(broadcast, 64, 5);
  check(rx[RX_FRAMES] == 5 && rx[RX_FOREIGN] == 0 && rx[RX_LOST] == 0, test, "broadcast");
}

void interleaved_sources_keep_separate_sequences() {
  const char *test = __func__;
  auto first = send(1500, 5, 1);
  auto second = send(1500, 5, 2);
  std::vector<Frame> frames;
  for (unsigned i = 0; i < 5; i++) {
    frames.push_back(first[i]);
    frames.push_back(second[i]);
  }
  auto rx = receive(frames, 1500, 10);
  check(rx[RX_FRAMES] == 10 && rx[RX_LOST] == 0 && rx[RX_REORDERED] == 0, test, "two sequence spaces");
  check(rx[RX_SOURCES] == 0x6 && rx[RX_PAYLOAD_ERRORS] == 0, test, "source bits");
}

void configured_multicast_groups_are_checked_per_source() {
  const char *test = __func__;
  for (unsigned size : {64u, 1500u}) {
    auto first = send(size, 5, 0, GROUP_HI, GROUP_LO);
    auto second = send(size, 5, 1, GROUP_HI, GROUP_LO | 0x100);
    auto other = send(size, 5, 2, GROUP_HI, GROUP_LO | 0x200);
    std::vector<Frame> frames;
    for (unsigned i = 0; i < 5; i++) {
      frames.push_back(other[i]);
      frames.push_back(second[i]);
      frames.push_back(first[i]);
    }
    auto rx = receive(frames, size, 10, 1, GROUP_HI, GROUP_LO | 0x100);
    check(rx[RX_FRAMES] == 10 && rx[RX_FOREIGN] == 5 && rx[RX_SOURCES] == 3, test, "two groups and one foreign group");
    check(rx[RX_LOST] == 0 && rx[RX_REORDERED] == 0 && rx[RX_HEADER_ERRORS] == 0, test, "independent sequences");
    check(rx[RX_PAYLOAD_ERRORS] == 0 && rx[RX_LENGTH_ERRORS] == 0 && rx[RX_IDLE_TIMEOUT] == 0, test, "intact complete burst");
    rx = receive(frames, size, 5);
    check(rx[RX_FRAMES] == 5 && rx[RX_FOREIGN] == 10 && rx[RX_SOURCES] == 1, test, "one configured group");
    check(rx[RX_LOST] == 0 && rx[RX_REORDERED] == 0 && rx[RX_PAYLOAD_ERRORS] == 0, test, "filtered streams do not affect sequences");
  }
}

void loss_and_corruption_are_detected_in_each_multicast_stream() {
  const char *test = __func__;
  for (unsigned damaged = 0; damaged < 2; damaged++) {
    std::vector<Frame> streams[2] = {send(1500, 5, 0, GROUP_HI, GROUP_LO),
                                    send(1500, 5, 1, GROUP_HI, GROUP_LO | 0x100)};
    streams[damaged][3][1].data.bit(100) = !streams[damaged][3][1].data.bit(100);
    std::vector<Frame> frames;
    for (unsigned i = 0; i < 5; i++)
      for (unsigned source = 0; source < 2; source++)
        if (source != damaged || i != 1) frames.push_back(streams[source][i]);
    auto rx = receive(frames, 1500, 10, 1, GROUP_HI, GROUP_LO | 0x100);
    check(rx[RX_FRAMES] == 9 && rx[RX_SOURCES] == 3 && rx[RX_FOREIGN] == 0, test, "both sources remain visible");
    check(rx[RX_LOST] == 1 && rx[RX_FIRST_LOST] == 1 && rx[RX_REORDERED] == 0, test, "one missing sequence");
    check(rx[RX_PAYLOAD_ERRORS] == 1 && rx[RX_IDLE_TIMEOUT] == 1, test, "corruption and incomplete burst");
  }
}

void swapped_frames_count_one_loss_and_one_reordering() {
  const char *test = __func__;
  auto frames = send(1500, 10, 0);
  std::swap(frames[6], frames[7]);
  auto rx = receive(frames, 1500, 10);
  check(rx[RX_FRAMES] == 10 && rx[RX_LOST] == 1 && rx[RX_REORDERED] == 1, test, "swap accounting");
  check(rx[RX_FIRST_LOST] == 6 && rx[RX_IDLE_TIMEOUT] == 0, test, "first lost sequence");
}

void frames_with_the_error_mark_are_counted_as_marked() {
  const char *test = __func__;
  auto frames = send(1500, 10, 0);
  frames[2].back().user = 1;
  frames[5].front().user = 1;
  frames[7].back().user = 1;
  auto rx = receive(frames, 1500, 10);
  check(rx[RX_FRAMES] == 10 && rx[RX_MARKED] == 2 && rx[RX_PAYLOAD_ERRORS] == 0, test, "marks at the last beat");
}

void listening_receiver_ends_on_idle_timeout() {
  const char *test = __func__;
  auto rx = receive({}, 1500, 0);
  check(rx[RX_FRAMES] == 0 && rx[RX_IDLE_TIMEOUT] == 1 && rx[RX_TOTAL_CYCLES_LO] == IDLE + 2, test, "idle exit");
}

void receiver_drains_queued_frames_until_idle() {
  const char *test = __func__;
  auto frames = send(64, 3, 0);
  auto foreign = send(128, 2, 0, 0x0200, 99);
  frames.insert(frames.end(), foreign.begin(), foreign.end());
  auto rx = receive(frames, 64, 0);
  check(rx[RX_FRAMES] == 3 && rx[RX_FOREIGN] == 2, test, "queued frames");
  check(rx[RX_BYTES_LO] == 3 * 64 + 2 * 128 && rx[RX_IDLE_TIMEOUT] == 1, test, "drained bytes and idle exit");
}

void acknowledged_frames_are_timed_from_the_first_beat_to_the_acknowledgement() {
  const char *test = __func__;
  for (unsigned size : {64u, 1500u}) {
    for (unsigned mode : {unsigned(ACK_LOOPBACK), unsigned(ACK_PAIR)}) {
      std::vector<Frame> sent;
      auto tx = send_acknowledged(size, 20, 20, mode, 1000, sent);
      const unsigned beats = (size + DATA_BYTES - 1) / DATA_BYTES;
      check(tx[TX_FRAMES] == 20 && tx[TX_ACKS] == 20 && tx[TX_ACK_TIMEOUT] == 0, test, "frames and acknowledgements");
      check(tx[TX_LATENCY_MIN] == beats && tx[TX_LATENCY_MAX] == beats, test, "last beat to waiting acknowledgement");
      check(tx[TX_LATENCY_SUM_LO] == 20 * beats && tx[TX_LATENCY_SUM_HI] == 0, test, "latency sum");
      auto plain = send(size, 20, 0);
      bool same = sent.size() == plain.size();
      for (size_t f = 0; same && f < sent.size(); f++) {
        same = sent[f].size() == plain[f].size();
        for (size_t b = 0; same && b < sent[f].size(); b++)
          same = sent[f][b].data == plain[f][b].data && sent[f][b].keep == plain[f][b].keep;
      }
      check(same, test, "the same frames as without acknowledgements");
    }
  }
}

void acknowledged_messages_are_timed_from_their_first_beat_to_the_acknowledgement() {
  const char *test = __func__;
  std::vector<Frame> sent;
  auto tx = send_acknowledged(1500, 12, 4, ACK_PAIR, 1000, sent, 3, 548);
  const unsigned beats = 2 * ((1500 + DATA_BYTES - 1) / DATA_BYTES) + (548 + DATA_BYTES - 1) / DATA_BYTES;
  check(tx[TX_FRAMES] == 12 && sent.size() == 12, test, "frames");
  check(tx[TX_ACKS] == 4 && tx[TX_ACK_TIMEOUT] == 0, test, "one acknowledgement per message");
  check(tx[TX_LATENCY_MIN] == beats && tx[TX_LATENCY_MAX] == beats, test, "all beats of a message to its acknowledgement");
  check(tx[TX_LATENCY_SUM_LO] == 4 * beats && tx[TX_LATENCY_SUM_HI] == 0, test, "latency sum");
}

void messages_end_with_their_last_frame_and_are_acknowledged_once() {
  const char *test = __func__;
  for (unsigned last : {548u, 40u, 1500u}) {
    auto frames = send(1500, 12, 0, LOCAL_HI, LOCAL_LO, 0, 0, 3, last);
    bool shapes = frames.size() == 12;
    for (size_t f = 0; shapes && f < frames.size(); f++) {
      const unsigned bytes = f % 3 == 2 ? last : 1500;
      const unsigned beats = (bytes + DATA_BYTES - 1) / DATA_BYTES;
      shapes = frames[f].size() == beats && keep_bytes(frames[f].back().keep) == bytes - (beats - 1) * DATA_BYTES &&
               get_lane(frames[f].front().data, HDR_SIZE) == bytes;
    }
    check(shapes, test, "two body frames and the last frame per message");
    std::vector<Frame> arrived;
    for (const Frame &frame : frames) arrived.push_back(padded(frame));
    auto rx = receive_acknowledging(arrived, 1500, 12, 1, ACK_PAIR, 3, last);
    check(rx.status[RX_FRAMES] == 12 && rx.status[RX_LOST] == 0 && rx.status[RX_HEADER_ERRORS] == 0, test, "frames");
    check(rx.status[RX_PAYLOAD_ERRORS] == 0 && rx.status[RX_LENGTH_ERRORS] == 0, test, "payload and length");
    check(rx.pair_acks == 4 && rx.loopback_acks == 0, test, "one acknowledgement per message");
  }
}

void missing_acknowledgement_ends_the_sender_after_the_timeout() {
  const char *test = __func__;
  std::vector<Frame> sent;
  auto tx = send_acknowledged(1500, 10, 4, ACK_PAIR, 100, sent);
  check(tx[TX_ACKS] == 4 && tx[TX_ACK_TIMEOUT] == 1, test, "four acknowledgements and the timeout");
  check(tx[TX_FRAMES] == 5 && sent.size() == 5, test, "the unacknowledged frame is the last one sent");
  check(tx[TX_TOTAL_CYCLES_LO] > 100, test, "the sender waited for the timeout");
}

void receiver_acknowledges_accepted_frames_on_the_selected_stream() {
  const char *test = __func__;
  auto frames = send(256, 10, 0);
  ethernet_flow::put_destination(frames[3][0].data, mac_address(0x0200, 7));
  auto pair = receive_acknowledging(frames, 256, 10, 1, ACK_PAIR);
  check(pair.status[RX_FRAMES] == 9 && pair.status[RX_FOREIGN] == 1, test, "accepted and foreign frames");
  check(pair.pair_acks == 9 && pair.loopback_acks == 0, test, "pair acknowledgements");
  auto loopback = receive_acknowledging(frames, 256, 10, 4, ACK_LOOPBACK);
  check(loopback.loopback_acks == 9 && loopback.pair_acks == 0, test, "loopback acknowledgements");
}

} // namespace

int main(int argc, char **argv) {
  complete_burst_is_counted_without_errors();
  short_frames_arrive_padded_to_60_bytes_without_errors();
  short_frames_without_padding_are_length_errors();
  gaps_send_the_same_frames();
  read_interval_spaces_the_beats_without_errors();
  dropped_frames_are_counted_as_lost_with_the_first_sequence();
  corrupted_payload_is_a_payload_error();
  corrupted_header_padding_is_ignored_but_header_fields_are_checked();
  truncated_and_extended_frames_are_length_errors();
  frames_for_other_destinations_are_foreign();
  group_and_broadcast_destinations_are_accepted();
  interleaved_sources_keep_separate_sequences();
  configured_multicast_groups_are_checked_per_source();
  loss_and_corruption_are_detected_in_each_multicast_stream();
  swapped_frames_count_one_loss_and_one_reordering();
  frames_with_the_error_mark_are_counted_as_marked();
  listening_receiver_ends_on_idle_timeout();
  receiver_drains_queued_frames_until_idle();
  acknowledged_frames_are_timed_from_the_first_beat_to_the_acknowledgement();
  missing_acknowledgement_ends_the_sender_after_the_timeout();
  receiver_acknowledges_accepted_frames_on_the_selected_stream();
  acknowledged_messages_are_timed_from_their_first_beat_to_the_acknowledgement();
  messages_end_with_their_last_frame_and_are_acknowledged_once();
  if (failures) {
    std::printf("%d failing checks\n", failures);
    return EXIT_FAILURE;
  }
  if (argc == 2) {
    FILE *output = std::fopen(argv[1], "wb");
    if (!output) return EXIT_FAILURE;
    for (unsigned size : {32u, 60u, 64u, 65u, 127u, 128u, 129u, 255u, 256u, 257u, 1500u, 9000u}) {
      for (const Frame &frame : send(size, 3, 2)) {
        for (const axis_word_t &word : frame) {
          for (unsigned byte = 0; byte < DATA_BYTES; byte++) {
            if (word.keep.bit(byte) && std::fputc(unsigned(word.data.range(byte * 8 + 7, byte * 8)), output) == EOF)
              return EXIT_FAILURE;
          }
        }
      }
    }
    if (std::fclose(output) != 0 || failures) return EXIT_FAILURE;
  }
  std::printf("kernel simulation passed at %d bits\n", DATA_WIDTH);
  return EXIT_SUCCESS;
}
