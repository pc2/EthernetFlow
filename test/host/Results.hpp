#pragma once

#include <cstdint>
#include <iomanip>
#include <iostream>
#include <ostream>
#include <string>

#include <EthernetFlow.hpp>
#include "Configuration.hpp"
#include "protocol.hpp"

using ethernet_flow::Counters;
using ethernet_flow::LinkStatus;

enum RoleBits : uint32_t { ROLE_SEND = 1, ROLE_RECV = 2 };
// The pause setting of a rank, global pause or a priority, flow control off is PAUSE_OFF.
constexpr int32_t PAUSE_OFF = -2;

// One rank's measurement of one case, gathered to rank zero as plain bytes.
struct RankRecord {
  uint32_t rank = 0;
  uint32_t port = 0;
  uint32_t role = 0;
  uint32_t size = 0;
  uint32_t packets = 0;
  uint32_t iterations = 0;
  uint32_t expected_frames = 0;
  uint32_t clock_hz = 0;
  uint32_t send_timeout = 0;
  uint32_t recv_timeout = 0;
  uint32_t stale_frames = 0;
  uint32_t mac_present = 0;
  int32_t pause = ethernet_flow::PAUSE_GLOBAL;
  uint32_t read_interval = 1;
  uint32_t expect_pause = 0;
  uint32_t non_member = 0;
  uint32_t tolerate_link_errors = 0;
  uint32_t acknowledged = 0;
  uint32_t message_bytes = 0;
  uint32_t message_frames = 1;
  uint32_t tx[ethernet_flow_test::TX_WORDS] = {};
  uint32_t rx[ethernet_flow_test::RX_WORDS] = {};
  Counters mac;
  LinkStatus link;
  double host_elapsed_s = 0.0;

  static uint64_t pair(const uint32_t *words, unsigned lo) {
    return uint64_t(words[lo]) | (uint64_t(words[lo + 1]) << 32);
  }
  uint32_t messages() const { return packets * iterations; }
  uint32_t frames() const { return messages() * message_frames; }
  uint64_t recv_bytes() const { return pair(rx, ethernet_flow_test::RX_BYTES_LO); }
  uint64_t recv_beats() const { return pair(rx, ethernet_flow_test::RX_BEATS_LO); }
  uint64_t sent_beats() const { return pair(tx, ethernet_flow_test::TX_BEATS_LO); }
  uint64_t recv_active_cycles() const {
    return recv_beats() ? pair(rx, ethernet_flow_test::RX_LAST_CYCLE_LO) - pair(rx, ethernet_flow_test::RX_FIRST_CYCLE_LO) + 1 : 0;
  }
  uint64_t send_active_cycles() const {
    return sent_beats() ? pair(tx, ethernet_flow_test::TX_LAST_CYCLE_LO) - pair(tx, ethernet_flow_test::TX_FIRST_CYCLE_LO) + 1 : 0;
  }
  double device_gbps() const {
    uint64_t cycles = recv_active_cycles();
    return cycles && clock_hz ? recv_bytes() * 8.0 / (double(cycles) / clock_hz) / 1e9 : 0.0;
  }
  double host_gbps() const { return host_elapsed_s > 0.0 ? recv_bytes() * 8.0 / host_elapsed_s / 1e9 : 0.0; }
  // A message's latency runs from the first beat of its first frame in the sender to the acknowledgement of its last frame by the receiver on the same card.
  double latency_ns(uint64_t cycles) const { return clock_hz ? cycles * 1e9 / clock_hz : 0.0; }
  double latency_mean_ns() const {
    const uint32_t acks = tx[ethernet_flow_test::TX_ACKS];
    return acks ? latency_ns(pair(tx, ethernet_flow_test::TX_LATENCY_SUM_LO)) / acks : 0.0;
  }
  // The MAC counts global and priority pause frames separately.
  uint64_t pause_sent() const { return uint64_t(mac.tx_pause_frames) + mac.tx_user_pause; }
  uint64_t pause_received() const { return uint64_t(mac.rx_pause_frames) + mac.rx_user_pause; }
  // A pause expectation proves that the case congested the path, receivers sent pause frames and senders were paused.
  bool pause_seen() const {
    if (!mac_present) return false;
    if ((expect_pause & EXPECT_PAUSE_RECEIVERS) && (role & ROLE_RECV) && pause_sent() == 0) return false;
    if ((expect_pause & EXPECT_PAUSE_SENDERS) && (role & ROLE_SEND) && (pause_received() == 0 || mac.tx_paused_cycles == 0))
      return false;
    return true;
  }
  // A frame damaged on the link reaches the receive kernel with the error mark.
  bool link_errors() const { return (mac_present && mac.frames_with_errors() != 0) || rx[ethernet_flow_test::RX_MARKED] != 0; }
  bool ok() const {
    if (send_timeout || recv_timeout) return false;
    if (expect_pause && !pause_seen()) return false;
    if (non_member && rx[ethernet_flow_test::RX_FOREIGN] != 0) return false;
    if ((role & ROLE_SEND) && tx[ethernet_flow_test::TX_FRAMES] != frames()) return false;
    // A frame above the transmit limit leaves cut and marked, so it never arrives intact.
    if ((role & ROLE_SEND) && mac_present && mac.tx_oversize_frames != 0) return false;
    // Every sender writes the own address of its port as source, another one would teach the switch a wrong port.
    if ((role & ROLE_SEND) && mac_present && mac.tx_foreign_source_frames != 0) return false;
    if (acknowledged && (role & ROLE_SEND) &&
        (tx[ethernet_flow_test::TX_ACKS] != messages() || tx[ethernet_flow_test::TX_ACK_TIMEOUT] != 0))
      return false;
    if (link_errors()) {
      // One damaged header can disturb the loss, order and error counts, but each damaged frame removes at most itself.
      if (!tolerate_link_errors) return false;
      return !(role & ROLE_RECV) || (rx[ethernet_flow_test::RX_FRAMES] <= expected_frames &&
                                     rx[ethernet_flow_test::RX_FRAMES] + mac.frames_with_errors() >= expected_frames);
    }
    if (role & ROLE_RECV)
      return rx[ethernet_flow_test::RX_FRAMES] == expected_frames && rx[ethernet_flow_test::RX_LOST] == 0 && rx[ethernet_flow_test::RX_HEADER_ERRORS] == 0 &&
             rx[ethernet_flow_test::RX_PAYLOAD_ERRORS] == 0 && rx[ethernet_flow_test::RX_LENGTH_ERRORS] == 0 && rx[ethernet_flow_test::RX_REORDERED] == 0;
    return true;
  }
};

inline std::string role_name(uint32_t role) {
  switch (role) {
  case ROLE_SEND: return "send";
  case ROLE_RECV: return "recv";
  case ROLE_SEND | ROLE_RECV: return "both";
  default: return "idle";
  }
}

inline std::string pause_text(int32_t pause) {
  if (pause == PAUSE_OFF) return "off";
  return pause == ethernet_flow::PAUSE_GLOBAL ? "global" : std::to_string(pause);
}

// Columns of the counters that the first columns leave out, the per class and per lane counters get one column each.
inline void print_counter_header(std::ostream &out) {
  using namespace ethernet_flow;
  out << "cmac_tx_frames,cmac_rx_frames,cmac_tx_stall_cycles,cmac_tx_fifo_max,cmac_tx_mac_frames,cmac_tx_unicast,"
         "cmac_tx_multicast,cmac_tx_broadcast,cmac_tx_vlan,cmac_tx_small,cmac_tx_large,cmac_tx_underflow,"
         "cmac_tx_overflow,cmac_tx_local_fault_events,cmac_rx_unicast,cmac_rx_multicast,cmac_rx_broadcast,cmac_rx_vlan,"
         "cmac_rx_packet_bad_fcs,cmac_rx_truncated,cmac_rx_bad_preamble,cmac_rx_bad_sfd,cmac_rx_inrange_err,"
         "cmac_rx_cut,cmac_rx_fifo_max,cmac_rx_aligned_lost,cmac_rx_status_lost,cmac_rx_block_lock_lost,"
         "cmac_rx_synced_err_events,cmac_rx_aligned_err_events,cmac_rx_misaligned_events,cmac_rx_hi_ber_events,"
         "cmac_rx_local_fault_events,cmac_rx_remote_fault_events,cmac_rx_received_local_fault_events,"
         "cmac_rx_internal_local_fault_events,cmac_rx_mf_err_events,cmac_rx_mf_len_err_events,"
         "cmac_rx_mf_repeat_err_events,cmac_rsfec_hi_ser_events,cmac_rsfec_codewords,cmac_rsfec_corrected,"
         "cmac_rsfec_uncorrected";
  for (uint32_t i = 0; i < MAX_FEC_LANES; i++) out << ",cmac_rsfec_symbol_errors_" << i;
  for (uint32_t i = 0; i < MAX_PCS_LANES; i++) out << ",cmac_rx_bip_errors_" << i;
  for (uint32_t i = 0; i < MAX_PCS_LANES; i++) out << ",cmac_rx_framing_errors_" << i;
  for (uint32_t i = 0; i < MAX_PCS_LANES; i++) out << ",cmac_rx_pcs_lane_" << i;
  for (uint32_t i = 0; i < PAUSE_CLASSES; i++) out << ",cmac_tx_pause_class_" << i;
  for (uint32_t i = 0; i < PAUSE_CLASSES; i++) out << ",cmac_rx_pause_xoff_" << i;
  for (uint32_t i = 0; i < PAUSE_CLASSES; i++) out << ",cmac_rx_pause_xon_" << i;
  for (uint32_t i = 0; i < PAUSE_CLASSES; i++) out << ",cmac_rx_pause_quanta_" << i;
}

inline void print_counter_values(std::ostream &out, const ethernet_flow::Counters &c) {
  using namespace ethernet_flow;
  out << c.tx_frames << ',' << c.rx_frames << ',' << c.tx_stall_cycles << ',' << c.tx_fifo_max << ','
      << c.tx_mac_frames << ',' << c.tx_unicast << ',' << c.tx_multicast << ',' << c.tx_broadcast << ',' << c.tx_vlan
      << ',' << c.tx_small << ',' << c.tx_large << ',' << c.tx_underflow << ',' << c.tx_overflow << ','
      << c.tx_local_fault_events << ',' << c.rx_unicast << ',' << c.rx_multicast << ',' << c.rx_broadcast << ','
      << c.rx_vlan << ',' << c.rx_packet_bad_fcs << ',' << c.rx_truncated << ',' << c.rx_bad_preamble << ','
      << c.rx_bad_sfd << ',' << c.rx_inrange_err << ',' << c.rx_cut_frames << ',' << c.rx_fifo_max << ','
      << c.rx_aligned_lost << ',' << c.rx_status_lost << ',' << c.rx_block_lock_lost << ',' << c.rx_synced_err_events
      << ',' << c.rx_aligned_err_events << ',' << c.rx_misaligned_events << ',' << c.rx_hi_ber_events << ','
      << c.rx_local_fault_events << ',' << c.rx_remote_fault_events << ',' << c.rx_received_local_fault_events << ','
      << c.rx_internal_local_fault_events << ',' << c.rx_mf_err_events << ',' << c.rx_mf_len_err_events << ','
      << c.rx_mf_repeat_err_events << ',' << c.rsfec_hi_ser_events << ',' << c.rsfec_codewords << ','
      << c.rsfec_corrected << ',' << c.rsfec_uncorrected;
  for (uint32_t i = 0; i < MAX_FEC_LANES; i++) out << ',' << c.rsfec_symbol_errors[i];
  for (uint32_t i = 0; i < MAX_PCS_LANES; i++) out << ',' << c.rx_bip_errors[i];
  for (uint32_t i = 0; i < MAX_PCS_LANES; i++) out << ',' << c.rx_framing_errors[i];
  for (uint32_t i = 0; i < MAX_PCS_LANES; i++) out << ',' << unsigned(c.rx_pcs_lane[i]);
  for (uint32_t i = 0; i < PAUSE_CLASSES; i++) out << ',' << c.tx_pause_class[i];
  for (uint32_t i = 0; i < PAUSE_CLASSES; i++) out << ',' << c.rx_pause_xoff[i];
  for (uint32_t i = 0; i < PAUSE_CLASSES; i++) out << ',' << c.rx_pause_xon[i];
  for (uint32_t i = 0; i < PAUSE_CLASSES; i++) out << ',' << c.rx_pause_quanta[i];
}

inline void print_csv_header(std::ostream &out) {
  out << "label,mode,ranks,rank,role,size,packets,iterations,expected_frames,"
         "sent_frames,sent_beats,send_stall_cycles,send_active_cycles,send_total_cycles,send_timeout,"
         "recv_frames,recv_beats,recv_bytes,foreign_frames,stale_frames,header_errors,payload_errors,length_errors,"
         "lost,reordered,first_lost,recv_active_cycles,recv_total_cycles,recv_idle_timeout,recv_timeout,"
         "recv_sources,clock_hz,host_elapsed_s,host_gbps,device_gbps,ok,"
         "cmac_tx_packets,cmac_tx_good_packets,cmac_tx_bytes,cmac_tx_good_bytes,cmac_tx_bad_fcs,"
         "cmac_tx_pause,cmac_tx_user_pause,cmac_tx_frame_error,cmac_rx_packets,cmac_rx_good_packets,"
         "cmac_rx_bytes,cmac_rx_good_bytes,cmac_rx_small,cmac_rx_large,cmac_rx_undersize,cmac_rx_fragmented,"
         "cmac_rx_oversize,cmac_rx_toolong,cmac_rx_jabber,cmac_rx_bad_fcs,cmac_rx_stomped_fcs,cmac_rx_bad_code,"
         "cmac_rx_pause,cmac_rx_user_pause,cmac_rx_dropped,cmac_tx_paused_count,cmac_tx_paused_cycles,"
         "cmac_pause_requests,cmac_pause_inflight_max,"
         "link_rx_status,link_rx_aligned,link_rx_misaligned,link_rx_aligned_err,link_rx_hi_ber,"
         "link_rx_remote_fault,link_rx_local_fault,link_rx_got_signal_os,link_tx_local_fault,"
         "pause,rx_interval,cmac_rx_filtered,non_member,port,acks,ack_timeout,latency_min_ns,latency_mean_ns,"
         "latency_max_ns,recv_marked,cmac_tx_oversize,cmac_rx_marked,cmac_tx_foreign_source,message_bytes,message_frames,";
  print_counter_header(out);
  out << '\n';
}

inline void print_csv_row(std::ostream &out, const std::string &label, const std::string &mode, int ranks,
                          const RankRecord &r) {
  using namespace ethernet_flow_test;
  out << label << ',' << mode << ',' << ranks << ',' << r.rank << ',' << role_name(r.role) << ',' << r.size << ','
      << r.packets << ',' << r.iterations << ',' << r.expected_frames << ',' << r.tx[TX_FRAMES] << ','
      << r.sent_beats() << ',' << RankRecord::pair(r.tx, TX_STALL_CYCLES_LO) << ',' << r.send_active_cycles()
      << ',' << RankRecord::pair(r.tx, TX_TOTAL_CYCLES_LO) << ',' << r.send_timeout << ',' << r.rx[RX_FRAMES]
      << ',' << r.recv_beats() << ',' << r.recv_bytes() << ',' << r.rx[RX_FOREIGN] << ',' << r.stale_frames << ','
      << r.rx[RX_HEADER_ERRORS]
      << ',' << r.rx[RX_PAYLOAD_ERRORS] << ',' << r.rx[RX_LENGTH_ERRORS] << ',' << r.rx[RX_LOST] << ','
      << r.rx[RX_REORDERED] << ',' << r.rx[RX_FIRST_LOST] << ',' << r.recv_active_cycles() << ','
      << RankRecord::pair(r.rx, RX_TOTAL_CYCLES_LO) << ',' << r.rx[RX_IDLE_TIMEOUT] << ',' << r.recv_timeout << ','
      << r.rx[RX_SOURCES] << ',' << r.clock_hz << ',' << std::fixed << std::setprecision(6) << r.host_elapsed_s
      << ',' << std::setprecision(3) << r.host_gbps() << ',' << r.device_gbps() << ',' << (r.ok() ? 1 : 0) << ','
      << r.mac.tx_packets << ',' << r.mac.tx_good_packets << ',' << r.mac.tx_bytes << ',' << r.mac.tx_good_bytes
      << ',' << r.mac.tx_bad_fcs << ',' << r.mac.tx_pause_frames << ',' << r.mac.tx_user_pause << ','
      << r.mac.tx_frame_error << ',' << r.mac.rx_packets << ',' << r.mac.rx_good_packets << ',' << r.mac.rx_bytes
      << ',' << r.mac.rx_good_bytes << ',' << r.mac.rx_small << ',' << r.mac.rx_large << ',' << r.mac.rx_undersize
      << ',' << r.mac.rx_fragment << ',' << r.mac.rx_oversize << ',' << r.mac.rx_toolong << ','
      << r.mac.rx_jabber << ',' << r.mac.rx_bad_fcs << ',' << r.mac.rx_stomped_fcs << ',' << r.mac.rx_bad_code
      << ',' << r.mac.rx_pause_frames << ',' << r.mac.rx_user_pause << ',' << r.mac.rx_dropped_frames << ','
      << r.mac.tx_paused_count << ',' << r.mac.tx_paused_cycles << ',' << r.mac.pause_request_count << ','
      << r.mac.pause_inflight_max << ',' << r.link.rx_status << ','
      << r.link.rx_aligned << ',' << r.link.rx_misaligned << ',' << r.link.rx_aligned_err << ',' << r.link.rx_hi_ber
      << ',' << r.link.rx_remote_fault << ',' << r.link.rx_local_fault << ',' << r.link.rx_got_signal_os << ','
      << r.link.tx_local_fault << ',' << pause_text(r.pause) << ',' << r.read_interval << ',' << r.mac.rx_filtered_frames
      << ',' << r.non_member << ',' << r.port << ',' << r.tx[TX_ACKS] << ',' << r.tx[TX_ACK_TIMEOUT] << ','
      << std::setprecision(1) << r.latency_ns(r.tx[TX_LATENCY_MIN]) << ',' << r.latency_mean_ns() << ','
      << r.latency_ns(r.tx[TX_LATENCY_MAX]) << ',' << r.rx[RX_MARKED] << ',' << r.mac.tx_oversize_frames << ','
      << r.mac.rx_marked_frames << ',' << r.mac.tx_foreign_source_frames << ',' << r.message_bytes << ',' << r.message_frames << ',';
  print_counter_values(out, r.mac);
  out << '\n';
}

inline void print_summary(std::ostream &out, const std::string &label, const RankRecord &r) {
  using namespace ethernet_flow_test;
  out << "[rank " << r.rank << " port " << r.port << "] " << label << " size=" << r.size;
  if (r.acknowledged) out << " message=" << r.message_bytes << " bytes in " << r.message_frames << " frames";
  out << " packets=" << r.packets
      << " iterations=" << r.iterations << " role=" << role_name(r.role) << " sent=" << r.tx[TX_FRAMES]
      << " stalls=" << RankRecord::pair(r.tx, TX_STALL_CYCLES_LO) << " recv=" << r.rx[RX_FRAMES] << "/"
      << r.expected_frames << " lost=" << r.rx[RX_LOST] << " reordered=" << r.rx[RX_REORDERED]
      << " header_errors=" << r.rx[RX_HEADER_ERRORS] << " payload_errors=" << r.rx[RX_PAYLOAD_ERRORS]
      << " length_errors=" << r.rx[RX_LENGTH_ERRORS] << " foreign=" << r.rx[RX_FOREIGN] << " stale=" << r.stale_frames
      << std::fixed
      << std::setprecision(3) << " device=" << r.device_gbps() << " Gbit/s host=" << r.host_gbps()
      << " Gbit/s mac_tx=" << r.mac.tx_good_packets << " mac_rx=" << r.mac.rx_good_packets
      << " frames_with_errors=" << r.mac.frames_with_errors() << " bad_fcs=" << r.mac.rx_bad_fcs
      << " bip=" << r.mac.bip_errors() << " link_events=" << r.mac.link_events()
      << " tx_underflow=" << r.mac.tx_underflow << " dropped=" << r.mac.rx_dropped_frames
      << " cut=" << r.mac.rx_cut_frames << " oversize=" << r.mac.tx_oversize_frames
      << " foreign_source=" << r.mac.tx_foreign_source_frames
      << " filtered=" << r.mac.rx_filtered_frames << " marked=" << r.rx[RX_MARKED] << " pause_rx="
      << r.pause_received() << " pause_tx=" << r.pause_sent();
  if (r.acknowledged && (r.role & ROLE_SEND))
    out << " acks=" << r.tx[TX_ACKS] << (r.tx[TX_ACK_TIMEOUT] ? " ack_timeout" : "") << std::setprecision(1)
        << " latency_ns=" << r.latency_ns(r.tx[TX_LATENCY_MIN]) << "/" << r.latency_mean_ns() << "/"
        << r.latency_ns(r.tx[TX_LATENCY_MAX]);
  out << (r.send_timeout || r.recv_timeout ? " TIMEOUT" : "") << (r.ok() ? " ok" : " FAILED") << std::endl;
}

struct LinkRecord {
  uint32_t rank = 0;
  uint32_t port = 0;
  uint32_t rs_fec = 0;
  LinkStatus link;
};

inline void print_link_csv(std::ostream &out, const LinkRecord *records, int count) {
  out << "rank,rs_fec,rx_status,rx_aligned,rx_misaligned,rx_aligned_err,rx_hi_ber,rx_remote_fault,"
         "rx_local_fault,rx_got_signal_os,tx_local_fault,port,rx_received_local_fault,rx_internal_local_fault,"
         "rsfec_aligned,rsfec_am_lock,rsfec_hi_ser\n";
  for (int i = 0; i < count; i++) {
    const LinkRecord &r = records[i];
    out << r.rank << ',' << r.rs_fec << ',' << r.link.rx_status << ',' << r.link.rx_aligned << ','
        << r.link.rx_misaligned << ',' << r.link.rx_aligned_err << ',' << r.link.rx_hi_ber << ','
        << r.link.rx_remote_fault << ',' << r.link.rx_local_fault << ',' << r.link.rx_got_signal_os << ','
        << r.link.tx_local_fault << ',' << r.port << ',' << r.link.rx_received_local_fault << ','
        << r.link.rx_internal_local_fault << ',' << r.link.rsfec_aligned << ',' << r.link.rsfec_am_lock << ','
        << r.link.rsfec_hi_ser << '\n';
  }
}
