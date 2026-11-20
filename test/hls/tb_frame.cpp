// C simulation of the frame helpers of the library for stream widths of 128, 512 and 1024 bits.
#include <EthernetFlowFrame.hpp>

#include <cstdio>
#include <vector>

using namespace ethernet_flow;

namespace {

int failures = 0;

void check(bool condition, const char *test, const char *what, int width, unsigned bytes = 0) {
  if (condition) return;
  std::printf("FAIL %s (%d bits, %u bytes): %s\n", test, width, bytes, what);
  failures++;
}

constexpr uint64_t DESTINATION = 0x0123456789abull;
constexpr uint64_t SOURCE = 0x020000000102ull;
constexpr unsigned ETHERTYPE = 0x88B5;
const std::vector<uint8_t> HEADER = {0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0x02, 0x00, 0x00, 0x00, 0x01, 0x02, 0x88, 0xB5};

std::vector<uint8_t> numbered(unsigned bytes) {
  std::vector<uint8_t> data(bytes);
  for (unsigned i = 0; i < bytes; i++) data[i] = uint8_t(i * 7 + 3);
  return data;
}

// Writes bytes as one frame or payload, the bytes behind the keep carry garbage that no helper may pass on.
template <int W> void write_bytes(hls::stream<basic_stream_word<W>> &stream, const std::vector<uint8_t> &bytes, bool mark) {
  constexpr unsigned B = W / 8;
  const unsigned beats = beats_for_bytes<W>(bytes.size());
  for (unsigned beat = 0; beat < beats; beat++) {
    basic_stream_word<W> word;
    for (unsigned i = 0; i < B; i++) {
      const unsigned index = beat * B + i;
      word.data.range(i * 8 + 7, i * 8) = index < bytes.size() ? bytes[index] : 0xEE;
    }
    const bool last = beat + 1 == beats;
    word.keep = last ? last_keep<W>(bytes.size()) : ~ap_uint<B>(0);
    word.strb = word.keep;
    word.last = last;
    word.user = last && mark;
    stream.write(word);
  }
}

struct Received {
  std::vector<uint8_t> bytes;
  unsigned beats = 0;
  unsigned frames = 0;
  bool well_formed = true;
  bool mark = false;
};

// Reads everything a stream holds, a well formed stream holds frames with full beats, a contiguous last keep and the mark only at the end.
template <int W> Received read_bytes(hls::stream<basic_stream_word<W>> &stream) {
  constexpr unsigned B = W / 8;
  Received received;
  bool open = false;
  while (!stream.empty()) {
    const basic_stream_word<W> word = stream.read();
    const unsigned valid = keep_bytes(word.keep);
    if (valid == 0 || word.keep != keep_for_bytes<W>(valid) || (!word.last && valid != B) || word.strb != word.keep)
      received.well_formed = false;
    if (word.user && !word.last) received.well_formed = false;
    for (unsigned i = 0; i < valid; i++) received.bytes.push_back(uint8_t(word.data.range(i * 8 + 7, i * 8)));
    received.beats++;
    open = !word.last;
    if (word.last) {
      received.frames++;
      received.mark = word.user;
    }
  }
  if (open) received.well_formed = false;
  return received;
}

template <int W> void header_fields_are_big_endian_at_their_wire_offsets() {
  const char *test = __func__;
  ap_uint<W> data = ~ap_uint<W>(0);
  put_header(data, DESTINATION, SOURCE, ETHERTYPE);
  for (unsigned i = 0; i < HEADER_BYTES; i++) check(data.range(i * 8 + 7, i * 8) == HEADER[i], test, "header byte", W, i);
  check(data.range(HEADER_BYTES * 8 + 7, HEADER_BYTES * 8) == 0xff, test, "the first payload byte stays", W);
  check(get_destination(data) == DESTINATION && get_source(data) == SOURCE && get_ethertype(data) == ETHERTYPE, test,
        "the getters return the written fields", W);
  put_source(data, BROADCAST_ADDRESS);
  check(get_destination(data) == DESTINATION && get_source(data) == BROADCAST_ADDRESS && get_ethertype(data) == ETHERTYPE,
        test, "one field changes alone", W);
}

void lanes_are_little_endian_words_of_four_bytes() {
  const char *test = __func__;
  ap_uint<512> data = 0;
  put_header(data, DESTINATION, SOURCE, ETHERTYPE);
  put_lane(data, FIRST_FREE_LANE, 0x11223344u);
  check(data.range(16 * 8 + 7, 16 * 8) == 0x44 && data.range(19 * 8 + 7, 19 * 8) == 0x11, test, "byte order", 512);
  check(get_lane(data, FIRST_FREE_LANE) == 0x11223344u && get_ethertype(data) == ETHERTYPE, test, "the first free lane", 512);
}

void group_addresses_have_bit_0_of_their_first_byte_set() {
  const char *test = __func__;
  check(is_group(0x010000000000ull) && is_group(0x0300000000aaull) && is_group(BROADCAST_ADDRESS), test, "groups", 512);
  check(!is_group(0x020000000001ull) && !is_group(0xfeffffffffffull), test, "unicast", 512);
}

template <int W> void keeps_follow_the_frame_length() {
  const char *test = __func__;
  constexpr unsigned B = W / 8;
  for (unsigned bytes = 0; bytes <= B + 1; bytes++) {
    const unsigned valid = bytes < B ? bytes : B;
    check(keep_bytes(keep_for_bytes<W>(bytes)) == valid, test, "keep of the first bytes", W, bytes);
    ap_uint<W> mask = 0;
    for (unsigned i = 0; i < valid; i++) mask.range(i * 8 + 7, i * 8) = 0xff;
    check(byte_mask(keep_for_bytes<W>(bytes)) == mask, test, "byte mask", W, bytes);
  }
  for (unsigned bytes = 1; bytes <= 3 * B; bytes++) {
    const unsigned beats = beats_for_bytes<W>(bytes);
    check((beats - 1) * B < bytes && bytes <= beats * B, test, "beats", W, bytes);
    check(keep_bytes(last_keep<W>(bytes)) == bytes - (beats - 1) * B, test, "last keep", W, bytes);
  }
}

// Payload lengths around every place where the frame gains a beat, up to three beats.
template <int W> std::vector<unsigned> payload_lengths() {
  constexpr unsigned B = W / 8;
  std::vector<unsigned> lengths;
  for (unsigned bytes = 1; bytes <= 3 * B + 1; bytes++) lengths.push_back(bytes);
  return lengths;
}

template <int W> void frames_carry_the_header_and_every_payload_byte() {
  const char *test = __func__;
  for (unsigned bytes : payload_lengths<W>()) {
    hls::stream<basic_stream_word<W>> payload, frames;
    write_bytes<W>(payload, numbered(bytes), false);
    frame<W>(payload, frames, DESTINATION, SOURCE, ETHERTYPE);
    const Received received = read_bytes<W>(frames);
    std::vector<uint8_t> expected = HEADER;
    const std::vector<uint8_t> data = numbered(bytes);
    expected.insert(expected.end(), data.begin(), data.end());
    check(received.well_formed && received.frames == 1 && !received.mark, test, "one well formed frame", W, bytes);
    check(received.bytes == expected, test, "header and payload bytes", W, bytes);
    check(received.beats == beats_for_bytes<W>(HEADER_BYTES + bytes), test, "the fewest beats", W, bytes);
    check(payload.empty(), test, "the whole payload is read", W, bytes);
  }
}

template <int W> void deframed_frames_return_their_header_and_payload() {
  const char *test = __func__;
  for (unsigned bytes : payload_lengths<W>()) {
    hls::stream<basic_stream_word<W>> payload, frames, returned;
    write_bytes<W>(payload, numbered(bytes), false);
    frame<W>(payload, frames, DESTINATION, SOURCE, ETHERTYPE);
    ap_uint<48> destination = 0, source = 0;
    ap_uint<16> ethertype = 0;
    deframe<W>(frames, returned, destination, source, ethertype);
    const Received received = read_bytes<W>(returned);
    check(destination == DESTINATION && source == SOURCE && ethertype == ETHERTYPE, test, "header", W, bytes);
    check(received.well_formed && received.frames == 1 && !received.mark, test, "one well formed payload", W, bytes);
    check(received.bytes == numbered(bytes), test, "payload bytes", W, bytes);
    check(received.beats == beats_for_bytes<W>(bytes), test, "the fewest beats", W, bytes);
    check(frames.empty(), test, "the whole frame is read", W, bytes);
  }
}

template <int W> void the_error_mark_moves_to_the_last_beat() {
  const char *test = __func__;
  for (unsigned bytes : payload_lengths<W>()) {
    hls::stream<basic_stream_word<W>> payload, frames, returned;
    write_bytes<W>(payload, numbered(bytes), true);
    frame<W>(payload, frames, DESTINATION, SOURCE, ETHERTYPE);
    const Received framed = read_bytes<W>(frames);
    check(framed.well_formed && framed.mark, test, "the frame ends marked", W, bytes);
    write_bytes<W>(frames, framed.bytes, true);
    ap_uint<48> destination = 0, source = 0;
    ap_uint<16> ethertype = 0;
    deframe<W>(frames, returned, destination, source, ethertype);
    const Received received = read_bytes<W>(returned);
    check(received.well_formed && received.mark && received.bytes == numbered(bytes), test, "the payload ends marked", W,
          bytes);
  }
}

template <int W> void padded_frames_deframe_with_their_padding() {
  const char *test = __func__;
  hls::stream<basic_stream_word<W>> frames, returned;
  std::vector<uint8_t> padded = HEADER;
  const std::vector<uint8_t> data = numbered(10);
  padded.insert(padded.end(), data.begin(), data.end());
  padded.resize(PADDED_FRAME_BYTES, 0);
  write_bytes<W>(frames, padded, false);
  ap_uint<48> destination = 0, source = 0;
  ap_uint<16> ethertype = 0;
  deframe<W>(frames, returned, destination, source, ethertype);
  std::vector<uint8_t> expected = data;
  expected.resize(PADDED_FRAME_BYTES - HEADER_BYTES, 0);
  const Received received = read_bytes<W>(returned);
  check(received.well_formed && received.bytes == expected, test, "payload and padding", W);
}

template <int W> void frames_without_payload_deframe_to_nothing() {
  const char *test = __func__;
  for (unsigned bytes : {4u, HEADER_BYTES}) {
    hls::stream<basic_stream_word<W>> frames, returned;
    std::vector<uint8_t> short_frame(HEADER.begin(), HEADER.begin() + bytes);
    write_bytes<W>(frames, short_frame, false);
    std::vector<uint8_t> next = HEADER;
    next.resize(PADDED_FRAME_BYTES, 0);
    write_bytes<W>(frames, next, false);
    ap_uint<48> destination = 0, source = 0;
    ap_uint<16> ethertype = 0;
    deframe<W>(frames, returned, destination, source, ethertype);
    check(returned.empty() && frames.size() == beats_for_bytes<W>(PADDED_FRAME_BYTES), test,
          "no payload and only the first frame read", W, bytes);
    read_bytes<W>(frames);
  }
}

template <int W> void run() {
  header_fields_are_big_endian_at_their_wire_offsets<W>();
  keeps_follow_the_frame_length<W>();
  frames_carry_the_header_and_every_payload_byte<W>();
  deframed_frames_return_their_header_and_payload<W>();
  the_error_mark_moves_to_the_last_beat<W>();
  padded_frames_deframe_with_their_padding<W>();
  frames_without_payload_deframe_to_nothing<W>();
}

} // namespace

int main() {
  lanes_are_little_endian_words_of_four_bytes();
  group_addresses_have_bit_0_of_their_first_byte_set();
  run<128>();
  run<512>();
  run<1024>();
  if (failures) {
    std::printf("%d frame helper checks failed\n", failures);
    return 1;
  }
  std::printf("frame simulation passed\n");
  return 0;
}
