// C simulation of the sender and receiver kernels with injected faults.
#include <array>
#include <cstdio>
#include <cstdlib>
#include <vector>

#include "common.hpp"

extern "C" {
void eth_send(hls::stream<axis_word_t> &tx_axis, unsigned *status, unsigned dst_mac_hi, unsigned dst_mac_lo,
              unsigned src_mac_hi, unsigned src_mac_lo, unsigned ethertype, unsigned packet_size, unsigned frames,
              unsigned source_id, unsigned pattern_seed, unsigned gap_frames, unsigned gap_cycles);
void eth_recv(hls::stream<axis_word_t> &rx_axis, data_t *capture_mem, unsigned *status, unsigned local_mac_hi,
              unsigned local_mac_lo, unsigned group_mac_hi, unsigned group_mac_lo, unsigned ethertype,
              unsigned packet_size, unsigned expected_frames, unsigned capture_beats, unsigned idle_timeout_cycles,
              unsigned pattern_seed, unsigned read_interval);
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

std::vector<Frame> send(unsigned size, unsigned frames, unsigned source, unsigned dst_hi = LOCAL_HI,
                        unsigned dst_lo = LOCAL_LO, unsigned gap_frames = 0, unsigned gap_cycles = 0) {
  hls::stream<axis_word_t> stream;
  unsigned status[TX_WORDS] = {};
  eth_send(stream, status, dst_hi, dst_lo, 0x0200, source + 1, ETHERTYPE, size, frames, source, SEED, gap_frames,
           gap_cycles);
  check(status[TX_FRAMES] == frames && status[TX_STALL_CYCLES_LO] == 0, "send", "frame count or stalls");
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
  check(result.size() == frames, "send", "frames on the stream");
  return result;
}

std::array<unsigned, RX_WORDS> receive(const std::vector<Frame> &frames, unsigned size, unsigned expected,
                                       unsigned read_interval = 1) {
  hls::stream<axis_word_t> stream;
  for (const Frame &frame : frames)
    for (const axis_word_t &word : frame) stream.write(word);
  static data_t capture[CAPTURE_BEATS];
  std::array<unsigned, RX_WORDS> status{};
  eth_recv(stream, capture, status.data(), LOCAL_HI, LOCAL_LO, GROUP_HI, GROUP_LO, ETHERTYPE, size, expected, 8, IDLE,
           SEED, read_interval);
  return status;
}

void complete_burst_is_counted_without_errors() {
  const char *test = __func__;
  for (unsigned size : {64u, 65u, 127u, 128u, 1500u, 9000u}) {
    auto frames = send(size, 50, 0);
    auto rx = receive(frames, size, 50);
    const unsigned beats = (size + 63) / 64;
    check(rx[RX_FRAMES] == 50 && rx[RX_BEATS_LO] == 50 * beats && rx[RX_BEATS_HI] == 0, test, "frames and beats");
    check(rx[RX_BYTES_LO] == 50 * size && rx[RX_BYTES_HI] == 0, test, "bytes");
    check(rx[RX_LOST] == 0 && rx[RX_REORDERED] == 0 && rx[RX_HEADER_ERRORS] == 0, test, "sequence");
    check(rx[RX_PAYLOAD_ERRORS] == 0 && rx[RX_LENGTH_ERRORS] == 0 && rx[RX_FOREIGN] == 0, test, "payload");
    check(rx[RX_IDLE_TIMEOUT] == 0 && rx[RX_FIRST_LOST] == NO_SEQUENCE && rx[RX_SOURCES] == 1, test, "exit");
    check(rx[RX_LAST_CYCLE_LO] - rx[RX_FIRST_CYCLE_LO] + 1 == 50 * beats, test, "active cycles");
    check(rx[RX_CAPTURED_BEATS] == 8, test, "captured beats");
  }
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
    const unsigned beats = 20 * ((size + 63) / 64);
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
  put_mac(frames[5][0].data, 0, mac_address(0x0200, 7));
  put_ethertype(frames[8][0].data, 0x0800);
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

void swapped_frames_count_one_loss_and_one_reordering() {
  const char *test = __func__;
  auto frames = send(1500, 10, 0);
  std::swap(frames[6], frames[7]);
  auto rx = receive(frames, 1500, 10);
  check(rx[RX_FRAMES] == 10 && rx[RX_LOST] == 1 && rx[RX_REORDERED] == 1, test, "swap accounting");
  check(rx[RX_FIRST_LOST] == 6 && rx[RX_IDLE_TIMEOUT] == 0, test, "first lost sequence");
}

void listening_receiver_ends_on_idle_timeout() {
  const char *test = __func__;
  auto rx = receive({}, 1500, 0);
  check(rx[RX_FRAMES] == 0 && rx[RX_IDLE_TIMEOUT] == 1 && rx[RX_TOTAL_CYCLES_LO] == IDLE + 2, test, "idle exit");
}

} // namespace

int main() {
  complete_burst_is_counted_without_errors();
  gaps_send_the_same_frames();
  read_interval_spaces_the_beats_without_errors();
  dropped_frames_are_counted_as_lost_with_the_first_sequence();
  corrupted_payload_is_a_payload_error();
  corrupted_header_padding_is_ignored_but_header_fields_are_checked();
  truncated_and_extended_frames_are_length_errors();
  frames_for_other_destinations_are_foreign();
  group_and_broadcast_destinations_are_accepted();
  interleaved_sources_keep_separate_sequences();
  swapped_frames_count_one_loss_and_one_reordering();
  listening_receiver_ends_on_idle_timeout();
  if (failures) {
    std::printf("%d failing checks\n", failures);
    return EXIT_FAILURE;
  }
  std::printf("kernel simulation passed\n");
  return EXIT_SUCCESS;
}
