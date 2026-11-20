/*
 * Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
 * SPDX-License-Identifier: MIT
 */

// Frame helpers for HLS kernels on the EthernetFlow streams.
// A frame starts with the Ethernet header in the first beat, byte 0 of a beat is in bits 7:0.
// The header fields are big endian on the wire.
// An address is the 48 bit value with the first byte on the wire most significant, like in the host API.
// Lane i of a beat is the little endian 32 bit word in bytes 4i to 4i + 3.
// The helpers take beats of any width W that holds whole lanes and more than the header, so they also serve wider streams.
// Functions without a beat argument take the width as template argument and default to the 512 bits of this kernel.

#pragma once

#include <ap_axi_sdata.h>
#include <ap_int.h>
#include <cstdint>
#include <hls_stream.h>

namespace ethernet_flow {

// One beat of a stream of W bits, the user bit is the error mark at the last beat of a frame.
template <int W> using basic_stream_word = ap_axiu<W, 1, 0, 0>;
// One beat of tx_axis or rx_axis of this kernel.
using stream_word = basic_stream_word<512>;

// Destination, source and EtherType, the payload starts behind them.
constexpr unsigned HEADER_BYTES = 14;
// Received frames hold at least this many bytes, because every transmitter pads shorter frames with zero bytes.
constexpr unsigned PADDED_FRAME_BYTES = 60;
// Lane 4 is the first lane behind the header, lane 3 also covers the EtherType.
constexpr unsigned FIRST_FREE_LANE = 4;
constexpr uint64_t BROADCAST_ADDRESS = 0xffffffffffffull;

namespace detail {

template <int W> constexpr bool valid_width = W % 32 == 0 && W / 8 > int(HEADER_BYTES);

template <int W> void put_address(ap_uint<W> &data, unsigned offset, ap_uint<48> address)
{
    for (unsigned i = 0; i < 6; i++) {
#pragma HLS UNROLL
        data.range((offset + i) * 8 + 7, (offset + i) * 8) = address.range((5 - i) * 8 + 7, (5 - i) * 8);
    }
}

template <int W> ap_uint<48> get_address(const ap_uint<W> &data, unsigned offset)
{
    ap_uint<48> address = 0;
    for (unsigned i = 0; i < 6; i++) {
#pragma HLS UNROLL
        address.range((5 - i) * 8 + 7, (5 - i) * 8) = data.range((offset + i) * 8 + 7, (offset + i) * 8);
    }
    return address;
}

} // namespace detail

// A group address has bit 0 of its first byte set, broadcast is a group address as well.
inline bool is_group(ap_uint<48> address) { return address.bit(40); }

template <int W> void put_destination(ap_uint<W> &data, ap_uint<48> address)
{
    static_assert(detail::valid_width<W>, "a beat holds whole lanes and more than the header");
    detail::put_address(data, 0, address);
}

template <int W> void put_source(ap_uint<W> &data, ap_uint<48> address)
{
    static_assert(detail::valid_width<W>, "a beat holds whole lanes and more than the header");
    detail::put_address(data, 6, address);
}

template <int W> void put_ethertype(ap_uint<W> &data, ap_uint<16> ethertype)
{
    static_assert(detail::valid_width<W>, "a beat holds whole lanes and more than the header");
    data.range(103, 96) = ethertype.range(15, 8);
    data.range(111, 104) = ethertype.range(7, 0);
}

// Writes the header into the first 14 bytes of the first beat of a frame and leaves the other bytes unchanged.
template <int W> void put_header(ap_uint<W> &data, ap_uint<48> destination, ap_uint<48> source, ap_uint<16> ethertype)
{
    put_destination(data, destination);
    put_source(data, source);
    put_ethertype(data, ethertype);
}

template <int W> ap_uint<48> get_destination(const ap_uint<W> &data)
{
    static_assert(detail::valid_width<W>, "a beat holds whole lanes and more than the header");
    return detail::get_address(data, 0);
}

template <int W> ap_uint<48> get_source(const ap_uint<W> &data)
{
    static_assert(detail::valid_width<W>, "a beat holds whole lanes and more than the header");
    return detail::get_address(data, 6);
}

template <int W> ap_uint<16> get_ethertype(const ap_uint<W> &data)
{
    static_assert(detail::valid_width<W>, "a beat holds whole lanes and more than the header");
    ap_uint<16> ethertype = 0;
    ethertype.range(15, 8) = data.range(103, 96);
    ethertype.range(7, 0) = data.range(111, 104);
    return ethertype;
}

template <int W> void put_lane(ap_uint<W> &data, unsigned lane, ap_uint<32> value)
{
    data.range(lane * 32 + 31, lane * 32) = value;
}

template <int W> ap_uint<32> get_lane(const ap_uint<W> &data, unsigned lane) { return data.range(lane * 32 + 31, lane * 32); }

// The keep of a beat whose first bytes are valid, a count from the beat size on keeps every byte.
template <int W = 512> ap_uint<W / 8> keep_for_bytes(unsigned bytes)
{
    ap_uint<W / 8> keep = 0;
    for (int i = 0; i < W / 8; i++) {
#pragma HLS UNROLL
        keep.bit(i) = i < int(bytes);
    }
    return keep;
}

// The valid bytes of a keep, valid bytes start at byte 0, so the count follows from the leading zeros.
template <int K> unsigned keep_bytes(ap_uint<K> keep)
{
#pragma HLS INLINE
    return K - keep.countLeadingZeros();
}

// The data mask of the valid bytes of a keep.
template <int K> ap_uint<8 * K> byte_mask(ap_uint<K> keep)
{
    ap_uint<8 * K> mask;
    for (int i = 0; i < K; i++) {
#pragma HLS UNROLL
        mask.range(i * 8 + 7, i * 8) = keep.bit(i) ? 0xff : 0x00;
    }
    return mask;
}

// The beats of a frame of at least one byte and the keep of its last beat.
template <int W = 512> unsigned beats_for_bytes(unsigned frame_bytes) { return (frame_bytes + W / 8 - 1) / (W / 8); }

template <int W = 512> ap_uint<W / 8> last_keep(unsigned frame_bytes)
{
    return keep_for_bytes<W>(frame_bytes - (beats_for_bytes<W>(frame_bytes) - 1) * (W / 8));
}

// Writes the frame of one payload that starts at byte 0 of its first beat, with the header in front of it.
// The frame takes one beat more than the payload when the last payload beat holds more than W / 8 - 14 bytes.
// The error mark of the last payload beat moves to the last beat of the frame.
// Every call frames one payload, so a short payload pays the few cycles in which the pipeline fills.
template <int W>
void frame(hls::stream<basic_stream_word<W>> &payload, hls::stream<basic_stream_word<W>> &frames,
           ap_uint<48> destination, ap_uint<48> source, ap_uint<16> ethertype)
{
    static_assert(detail::valid_width<W>, "a beat holds whole lanes and more than the header");
    constexpr int B = W / 8;
    constexpr int H = HEADER_BYTES;
    const ap_uint<B> header_keep = keep_for_bytes<W>(H);
    // The bytes that open the next frame beat, first the header, then the end of the previous payload beat.
    ap_uint<W> carry = 0;
    put_header(carry, destination, source, ethertype);
    ap_uint<B> tail_keep = 0;
    bool tail_mark = false;
    bool tail = false;
    bool done = false;
frame_beats:
    while (!done) {
#pragma HLS PIPELINE II = 1
        basic_stream_word<W> out;
        out.data = carry;
        out.keep = tail_keep;
        out.last = 1;
        out.user = tail_mark;
        if (tail) {
            done = true;
        } else {
            const basic_stream_word<W> in = payload.read();
            const bool extra = in.last && in.keep.bit(B - H);
            out.data = (in.data << (8 * H)) | carry;
            out.keep = (in.keep << H) | header_keep;
            out.last = in.last && !extra;
            out.user = in.last && !extra && in.user;
            carry = in.data >> (8 * (B - H));
            tail_keep = in.keep >> (B - H);
            tail_mark = in.user;
            tail = extra;
            done = in.last && !extra;
        }
        out.strb = out.keep;
        frames.write(out);
    }
}

// Reads one frame, returns its header and writes its payload starting at byte 0 of the first beat.
// The payload of a frame below 60 bytes ends with the padding of its transmitter, so short messages carry their own length.
// A frame without bytes behind the header writes no payload, which never happens for received frames.
// The error mark of the last frame beat moves to the last beat of the payload.
template <int W>
void deframe(hls::stream<basic_stream_word<W>> &frames, hls::stream<basic_stream_word<W>> &payload,
             ap_uint<48> &destination, ap_uint<48> &source, ap_uint<16> &ethertype)
{
    static_assert(detail::valid_width<W>, "a beat holds whole lanes and more than the header");
    constexpr int B = W / 8;
    constexpr int H = HEADER_BYTES;
    // The rest of the previous frame beat behind the header offset, it opens the next payload beat.
    ap_uint<W> hold = 0;
    ap_uint<B> hold_keep = 0;
    bool hold_mark = false;
    bool first = true;
    bool flush = false;
    bool done = false;
deframe_beats:
    while (!done) {
#pragma HLS PIPELINE II = 1
        basic_stream_word<W> out;
        out.data = hold;
        out.keep = hold_keep;
        out.last = 1;
        out.user = hold_mark;
        bool write = false;
        if (flush) {
            write = hold_keep != 0;
            done = true;
        } else {
            const basic_stream_word<W> in = frames.read();
            // A last beat of at most 14 bytes completes the payload beat it fills.
            const bool ends = in.last && !in.keep.bit(H);
            if (first) {
                destination = get_destination(in.data);
                source = get_source(in.data);
                ethertype = get_ethertype(in.data);
            } else {
                out.data = hold | (in.data << (8 * (B - H)));
                out.keep = hold_keep | (in.keep << (B - H));
                out.last = ends;
                out.user = ends && in.user;
                write = true;
            }
            done = in.last && !first && ends;
            flush = in.last && !done;
            hold = in.data >> (8 * H);
            hold_keep = in.keep >> H;
            hold_mark = in.user;
            first = false;
        }
        out.strb = out.keep;
        if (write) payload.write(out);
    }
}

} // namespace ethernet_flow
