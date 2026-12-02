#pragma once

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <iostream>
#include <set>
#include <sstream>
#include <string>
#include <vector>

#include <cxxopts.hpp>
#include <EthernetFlow.hpp>

#include "protocol.hpp"

struct MacAddress {
  uint32_t hi = 0; // bytes zero and one
  uint32_t lo = 0; // bytes two to five

  // Byte four identifies the port in each unicast and multicast address.
  static MacAddress unicast(uint32_t rank, uint32_t port = 0) { return {0x0200u, port << 8 | rank}; }
  static MacAddress group(uint32_t port = 0) { return {0x0300u, port << 8 | 1u}; }
  // Ranks outside the multicast group listen for this one, so a frame of the test group is foreign to them.
  static MacAddress other_group(uint32_t port = 0) { return {0x0300u, port << 8 | 2u}; }
  static MacAddress broadcast() { return {0xffffu, 0xffffffffu}; }

  uint64_t value() const { return uint64_t(hi & 0xffffu) << 32 | lo; }

  std::string to_string() const {
    char text[18];
    std::snprintf(text, sizeof text, "%02X:%02X:%02X:%02X:%02X:%02X", (hi >> 8) & 0xff, hi & 0xff,
                  (lo >> 24) & 0xff, (lo >> 16) & 0xff, (lo >> 8) & 0xff, lo & 0xff);
    return text;
  }
};

enum ExpectPauseBits : uint32_t { EXPECT_PAUSE_RECEIVERS = 1, EXPECT_PAUSE_SENDERS = 2 };

// A message counts its payload bytes, every frame carries the Ethernet and benchmark headers in front of its share.
// A message spans as many frames of the frame size as it needs, the last frame carries the rest of the payload.
// A message that fits one frame is a single frame of its payload and the headers.
struct Message {
  uint32_t bytes = 0;
  uint32_t frame_bytes = 0;
  uint32_t frames = 1;
  uint32_t last_bytes = 0;

  static Message single(uint32_t size) { return {size - ethernet_flow_test::PAYLOAD_OFFSET, size, 1, size}; }
  static Message split(uint32_t bytes, uint32_t frame_size) {
    const uint32_t payload = frame_size - ethernet_flow_test::PAYLOAD_OFFSET;
    if (bytes <= payload) return single(bytes + ethernet_flow_test::PAYLOAD_OFFSET);
    const uint32_t frames = uint32_t((uint64_t(bytes) + payload - 1) / payload);
    return {bytes, frame_size, frames, bytes - (frames - 1) * payload + ethernet_flow_test::PAYLOAD_OFFSET};
  }
};

inline void fail_configuration(const std::string &message) {
  std::cerr << "host_ethernet_flow_test: " << message << std::endl;
  std::exit(EXIT_FAILURE);
}

inline std::vector<uint32_t> parse_list(const std::string &text, const char *name) {
  std::vector<uint32_t> values;
  std::stringstream stream(text);
  std::string item;
  while (std::getline(stream, item, ',')) {
    if (item.empty()) continue;
    char *end = nullptr;
    unsigned long value = std::strtoul(item.c_str(), &end, 10);
    if (*end != '\0' || value > 0xfffffffful) fail_configuration(std::string("invalid ") + name + ": " + item);
    values.push_back(uint32_t(value));
  }
  if (values.empty()) fail_configuration(std::string("empty ") + name + " list");
  return values;
}

class Configuration {
public:
  std::string xclbin_path;
  std::string device;
  std::string mode = "unicast";
  std::string label = "run";
  std::string csv_path = "results.csv";
  std::string link_csv_path = "link.csv";
  std::vector<uint32_t> sizes{1500};
  std::vector<uint32_t> messages; // Message payload bytes, empty sends single frames.
  std::vector<uint32_t> packets{1000};
  uint32_t iterations = 1;
  uint32_t ethertype = 0x88B5;
  uint32_t idle_timeout_ms = 2000;
  uint32_t drain_idle_ms = 50;
  uint32_t timeout_ms = 120000;
  uint32_t capture_beats = 8;
  uint32_t warmup_frames = 16;
  uint32_t warmup_timeout_ms = 30000;
  bool strict = false;
  bool check_link = false;
  bool check_vlan_isolation = false;
  bool multicast_per_port = false;
  std::optional<ethernet_flow::Fec> fec; // FEC at link up, unset keeps the image default.
  uint32_t max_frame = 0; // Longest transmitted frame, zero keeps the image default.
  std::string pause;  // off, global or a priority, empty keeps the image default.
  uint32_t rx_interval = 1;
  uint32_t rx_delay_ms = 0;
  uint32_t gap_frames = 0;
  bool pma_loopback = false;
  uint32_t gap_cycles = 64;
  uint32_t expect_pause = 0;
  bool rx_filter = true;
  uint32_t group_members = 0; // Ranks one to N join the multicast group, zero includes every receiving rank.
  std::vector<uint32_t> ports{0};
  bool cross_ports = false;
  bool tolerate_link_errors = false;

  // Latency frames come back on the other port of the own card with cross-ports, otherwise on the looped port itself.
  uint32_t ack_mode() const {
    if (mode != "latency") return ethernet_flow_test::ACK_NONE;
    return cross_ports ? ethernet_flow_test::ACK_PAIR : ethernet_flow_test::ACK_LOOPBACK;
  }

  std::vector<Message> messages_for(uint32_t size) const {
    if (messages.empty()) return {Message::single(size)};
    std::vector<Message> result;
    for (uint32_t bytes : messages) result.push_back(Message::split(bytes, size));
    return result;
  }

  Configuration(int argc, char **argv) {
    cxxopts::Options options("host_ethernet_flow_test", "EthernetFlow validation");
    options.add_options()
        ("p,xclbin", "Path to the xclbin", cxxopts::value<std::string>())
        ("d,device", "XRT device index or PCI address", cxxopts::value<std::string>()->default_value(""))
        ("m,mode", "Traffic pattern: unicast, bidir, multicast, incast or latency, latency sends one message at a time to the own card, from port p to port 1 - p with cross-ports and otherwise back to port p, which needs looped ports",
         cxxopts::value<std::string>()->default_value("unicast"))
        ("s,sizes", "Comma separated frame sizes in bytes including the Ethernet header",
         cxxopts::value<std::string>()->default_value("1500"))
        ("messages", "Comma separated message payloads in bytes, latency acknowledges each message, unicast and bidir stream messages without acknowledgements, unset sends single frames",
         cxxopts::value<std::string>()->default_value(""))
        ("n,packets", "Comma separated frame counts per burst, message counts when messages are selected",
         cxxopts::value<std::string>()->default_value("1000"))
        ("i,iterations", "Bursts per case", cxxopts::value<uint32_t>()->default_value("1"))
        ("l,label", "Case label written to the CSV", cxxopts::value<std::string>()->default_value("run"))
        ("ethertype", "Ethertype in hexadecimal", cxxopts::value<std::string>()->default_value("0x88B5"))
        ("idle-timeout-ms", "Receiver exits after this idle time", cxxopts::value<uint32_t>()->default_value("2000"))
        ("drain-idle-ms", "Idle time of the receiver that empties the stream before each case",
         cxxopts::value<uint32_t>()->default_value("50"))
        ("timeout-ms", "Host wait limit per kernel", cxxopts::value<uint32_t>()->default_value("120000"))
        ("capture-beats", "Received beats copied to the host for inspection",
         cxxopts::value<uint32_t>()->default_value("8"))
        ("warmup-frames", "Frames per rank and warmup round that teach the switch the MAC addresses",
         cxxopts::value<uint32_t>()->default_value("16"))
        ("warmup-timeout-ms", "Upper bound for repeating the warmup until the switch forwards every broadcast",
         cxxopts::value<uint32_t>()->default_value("30000"))
        ("strict", "Exit with status 2 when any rank reports loss, errors or timeouts",
         cxxopts::value<bool>()->default_value("false"))
        ("check-link", "Report the CMAC link state and exit", cxxopts::value<bool>()->default_value("false"))
        ("check-vlan-isolation", "Broadcast on each port in turn, requiring delivery on matching ports and no frames on the other ports",
         cxxopts::value<bool>()->default_value("false"))
        ("multicast-per-port", "Each multicast receiver expects only the stream from its matching sender port",
         cxxopts::value<bool>()->default_value("false"))
        ("fec", "FEC at link up: none, rs528 or rs544, unset keeps the image default", cxxopts::value<std::string>()->default_value(""))
        ("max-frame", "Longest transmitted frame in bytes without the frame check sequence, a longer frame leaves cut and marked, zero keeps the image default",
         cxxopts::value<uint32_t>()->default_value("0"))
        ("pause", "Flow control: off, global, or a priority from 0 to 7 for priority flow control, unset keeps the image default",
         cxxopts::value<std::string>()->default_value(""))
        ("pma-loopback", "Every port loops its frames back inside its transceiver, nothing reaches the link partner",
         cxxopts::value<bool>()->default_value("false"))
        ("gap-frames", "Senders of the measured cases pause after every group of this many frames, zero sends without pauses",
         cxxopts::value<uint32_t>()->default_value("0"))
        ("gap-cycles", "Kernel cycles of every pause of a sender", cxxopts::value<uint32_t>()->default_value("64"))
        ("rx-interval", "The receiver reads at most one beat in this many cycles, above one it falls behind the link",
         cxxopts::value<uint32_t>()->default_value("1"))
        ("rx-delay-ms", "The receivers of the measured cases start this many milliseconds after the senders, so the frames wait in the RX FIFO and the switch",
         cxxopts::value<uint32_t>()->default_value("0"))
        ("expect-pause", "Rows fail without pause frames: receivers, senders or both, receivers must have sent them and senders must have been paused",
         cxxopts::value<std::string>()->default_value(""))
        ("rx-filter", "Receive address filter, on accepts the own address, broadcast and configured groups, off passes every frame",
         cxxopts::value<std::string>()->default_value("on"))
        ("group-members", "In multicast mode ranks one to N accept only their matching port's group, the others receive nothing, zero accepts every sender group unless multicast-per-port is set",
         cxxopts::value<uint32_t>()->default_value("0"))
        ("ports", "Comma separated QSFP ports that carry traffic together",
         cxxopts::value<std::string>()->default_value("0"))
        ("cross-ports", "Frames from port p go to port 1 - p of the destination, which needs both ports",
         cxxopts::value<bool>()->default_value("false"))
        ("tolerate-link-errors", "A port whose MAC flagged damaged frames passes when it missed at most that many frames and nothing else failed",
         cxxopts::value<bool>()->default_value("false"))
        ("csv", "Result CSV written by rank zero", cxxopts::value<std::string>()->default_value("results.csv"))
        ("link-csv", "Link CSV written by rank zero", cxxopts::value<std::string>()->default_value("link.csv"))
        ("h,help", "Print usage");

    auto result = options.parse(argc, argv);
    if (result.count("help")) {
      std::cout << options.help() << std::endl;
      std::exit(EXIT_SUCCESS);
    }
    if (!result.count("xclbin")) fail_configuration("--xclbin is required");

    xclbin_path = result["xclbin"].as<std::string>();
    device = result["device"].as<std::string>();
    mode = result["mode"].as<std::string>();
    label = result["label"].as<std::string>();
    csv_path = result["csv"].as<std::string>();
    link_csv_path = result["link-csv"].as<std::string>();
    sizes = parse_list(result["sizes"].as<std::string>(), "frame size");
    const std::string message_text = result["messages"].as<std::string>();
    if (!message_text.empty()) messages = parse_list(message_text, "message size");
    packets = parse_list(result["packets"].as<std::string>(), "frame count");
    iterations = result["iterations"].as<uint32_t>();
    ethertype = uint32_t(std::stoul(result["ethertype"].as<std::string>(), nullptr, 0));
    idle_timeout_ms = result["idle-timeout-ms"].as<uint32_t>();
    drain_idle_ms = result["drain-idle-ms"].as<uint32_t>();
    timeout_ms = result["timeout-ms"].as<uint32_t>();
    capture_beats = result["capture-beats"].as<uint32_t>();
    warmup_frames = result["warmup-frames"].as<uint32_t>();
    warmup_timeout_ms = result["warmup-timeout-ms"].as<uint32_t>();
    strict = result["strict"].as<bool>();
    check_link = result["check-link"].as<bool>();
    check_vlan_isolation = result["check-vlan-isolation"].as<bool>();
    multicast_per_port = result["multicast-per-port"].as<bool>();
    const std::string fec_text = result["fec"].as<std::string>();
    if (fec_text == "none") fec = ethernet_flow::Fec::none;
    else if (fec_text == "rs528") fec = ethernet_flow::Fec::rs528;
    else if (fec_text == "rs544") fec = ethernet_flow::Fec::rs544;
    else if (!fec_text.empty()) fail_configuration("fec must be none, rs528 or rs544");
    max_frame = result["max-frame"].as<uint32_t>();

    pause = result["pause"].as<std::string>();
    static const std::set<std::string> pause_values = {"", "off", "global", "0", "1", "2", "3", "4", "5", "6", "7"};
    if (!pause_values.count(pause)) fail_configuration("pause must be off, global or a priority from 0 to 7");
    rx_interval = result["rx-interval"].as<uint32_t>();
    rx_delay_ms = result["rx-delay-ms"].as<uint32_t>();
    gap_frames = result["gap-frames"].as<uint32_t>();
    pma_loopback = result["pma-loopback"].as<bool>();
    gap_cycles = result["gap-cycles"].as<uint32_t>();
    if (rx_interval == 0) fail_configuration("rx-interval must be positive");
    const std::string expect = result["expect-pause"].as<std::string>();
    if (expect == "receivers") expect_pause = EXPECT_PAUSE_RECEIVERS;
    else if (expect == "senders") expect_pause = EXPECT_PAUSE_SENDERS;
    else if (expect == "both") expect_pause = EXPECT_PAUSE_RECEIVERS | EXPECT_PAUSE_SENDERS;
    else if (!expect.empty()) fail_configuration("expect-pause must be receivers, senders or both");

    const std::string rx_filter_text = result["rx-filter"].as<std::string>();
    if (rx_filter_text != "on" && rx_filter_text != "off") fail_configuration("rx-filter must be on or off");
    rx_filter = rx_filter_text == "on";
    group_members = result["group-members"].as<uint32_t>();
    ports = parse_list(result["ports"].as<std::string>(), "port");
    for (uint32_t port : ports)
      if (port > 1) fail_configuration("ports must be 0 or 1");
    if (ports.size() == 2 && ports[0] == ports[1]) fail_configuration("ports must differ");
    if (ports.size() > 2) fail_configuration("at most two ports");
    cross_ports = result["cross-ports"].as<bool>();
    if (cross_ports && ports.size() != 2) fail_configuration("cross-ports needs both ports");
    if (check_vlan_isolation && (ports.size() != 2 || cross_ports || pma_loopback || check_link ||
                                 mode != "unicast" || !messages.empty() || rx_delay_ms != 0 || expect_pause != 0))
      fail_configuration("check-vlan-isolation needs both ports, unicast frames and immediate receivers without loopback, cross-ports, check-link or pause expectations");
    tolerate_link_errors = result["tolerate-link-errors"].as<bool>();

    static const std::set<std::string> modes = {"unicast", "bidir", "multicast", "incast", "latency"};
    if (!modes.count(mode)) fail_configuration("unknown mode " + mode);
    for (uint32_t size : sizes)
      if (size < ethernet_flow_test::MIN_FRAME_BYTES || size > ethernet_flow_test::MAX_FRAME_BYTES)
        fail_configuration("frame size " + std::to_string(size) + " is outside " +
                           std::to_string(ethernet_flow_test::MIN_FRAME_BYTES) + " to " +
                           std::to_string(ethernet_flow_test::MAX_FRAME_BYTES) + " bytes");
    if (!messages.empty() && mode != "latency" && mode != "unicast" && mode != "bidir")
      fail_configuration("messages need latency, unicast or bidir mode");
    for (uint32_t bytes : messages)
      if (bytes == 0) fail_configuration("messages need a payload");
    for (uint32_t size : sizes)
      if (!messages.empty() && size <= ethernet_flow_test::PAYLOAD_OFFSET)
        fail_configuration("messages need frames above " + std::to_string(ethernet_flow_test::PAYLOAD_OFFSET) +
                           " bytes, which carry payload behind the headers");
    uint32_t message_frames = 1;
    for (uint32_t size : sizes)
      for (const Message &message : messages_for(size))
        if (message.frames > message_frames) message_frames = message.frames;
    for (uint32_t count : packets)
      if (count == 0 || uint64_t(count) * iterations * message_frames > 0xffffffffull)
        fail_configuration("frame count times iterations and frames per message must fit 32 bits and be positive");
    if (iterations == 0 || idle_timeout_ms == 0 || drain_idle_ms == 0 || timeout_ms == 0)
      fail_configuration("iterations, timeouts and the drain idle time must be positive");
    if (ethertype > 0xffffu || ethertype < 0x0600u) fail_configuration("ethertype must be a 16 bit type value");
    if (capture_beats > ethernet_flow_test::CAPTURE_BEATS) capture_beats = ethernet_flow_test::CAPTURE_BEATS;
    if (warmup_frames == 0) fail_configuration("warmup frames must be positive");
  }
};
