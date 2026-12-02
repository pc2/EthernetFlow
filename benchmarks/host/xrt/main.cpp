#include <chrono>
#include <cstdlib>
#include <exception>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#include <mpi.h>

#include <experimental/xrt_xclbin.h>
#include <xclbin.h>
#include <xrt/xrt_device.h>

#include <EthernetFlow.hpp>
#include "Configuration.hpp"
#include "Kernel.hpp"
#include "Results.hpp"

using ethernet_flow::EthernetFlow;

namespace {

constexpr uint32_t PATTERN_SEED = 0x5EED0000u;
constexpr uint32_t DEFAULT_CLOCK_HZ = 300000000u;
constexpr uint32_t WARMUP_FRAME_BYTES = 64;
constexpr unsigned WARMUP_RETRY_MS = 250;

uint32_t kernel_clock_hz(const xrt::xclbin &xclbin) {
  try {
    const auto *topology = xclbin.get_axlf_section<const clock_freq_topology *>(CLOCK_FREQ_TOPOLOGY);
    if (topology)
      for (int i = 0; i < topology->m_count; i++)
        if (topology->m_clock_freq[i].m_type == CT_DATA)
          return uint32_t(topology->m_clock_freq[i].m_freq_Mhz) * 1000000u;
  } catch (const std::exception &) {
  }
  return 0;
}

int local_rank_in_node() {
  MPI_Comm node_comm;
  MPI_Comm_split_type(MPI_COMM_WORLD, MPI_COMM_TYPE_SHARED, 0, MPI_INFO_NULL, &node_comm);
  int local_rank = 0;
  MPI_Comm_rank(node_comm, &local_rank);
  MPI_Comm_free(&node_comm);
  return local_rank;
}

// The traffic role, receive membership and destination of one rank.
struct Roles {
  bool send = false;
  bool recv = false;
  bool member = true;
  bool group = false;
  uint32_t dst_rank = 0;
  uint32_t sources = 1;
};

// A multicast receiver outside the configured members accepts nothing and expects nothing.
// Latency frames stay on the own card, every rank sends to itself like a looped rank.
Roles assign_roles(const std::string &mode, int rank, int world, bool loopback, uint32_t group_members) {
  Roles roles;
  if (loopback || mode == "latency") {
    roles.send = roles.recv = true;
    roles.group = mode == "multicast";
    roles.dst_rank = uint32_t(rank);
  } else if (mode == "unicast") {
    roles.send = rank == 0;
    roles.recv = rank == 1;
    roles.dst_rank = 1;
  } else if (mode == "bidir") {
    roles.send = roles.recv = true;
    roles.dst_rank = uint32_t((rank + 1) % world);
  } else if (mode == "multicast") {
    roles.send = rank == 0;
    roles.recv = rank != 0;
    roles.member = rank != 0 && (group_members == 0 || uint32_t(rank) <= group_members);
    roles.group = true;
  } else {
    roles.send = rank != 0;
    roles.recv = rank == 0;
    roles.dst_rank = 0;
    roles.sources = uint32_t(world - 1);
  }
  return roles;
}

// One QSFP port of this rank with its MAC and its traffic kernels.
struct Port {
  Port(uint32_t index, xrt::device &device, xrt::uuid &uuid)
      : index(index), mac(index, device, uuid), send(device, uuid, index), recv(device, uuid, index) {}

  uint32_t index;
  EthernetFlow mac;
  SendKernel send;
  RecvKernel recv;
};

// What one port does in one case.
struct PortCase {
  Port *port = nullptr;
  MacAddress dst;
  bool send = false;
  bool recv = false;
  bool member = true;
  uint32_t expected = 0;
  MacAddress second_group;
};

struct Benchmark {
  const Configuration &config;
  int rank;
  int world;
  uint32_t clock_hz;

  uint32_t cycles(uint32_t ms) const {
    uint64_t count = uint64_t(ms) * clock_hz / 1000u;
    return count > 0xffffffffull ? 0xffffffffu : uint32_t(count);
  }

  // Frames that arrive after a receiver exited wait in the FIFO in front of it and would count for the next
  // case, so the receivers of every port swallow them until their streams stay idle.
  void drain(std::vector<PortCase> &cases, std::vector<RankRecord> &records) {
    for (PortCase &c : cases)
      c.port->recv.start(MacAddress::unicast(rank, c.port->index), MacAddress::group(c.port->index),
                         config.ethertype, WARMUP_FRAME_BYTES, 0, 0, cycles(config.drain_idle_ms), PATTERN_SEED);
    for (size_t i = 0; i < cases.size(); i++) {
      if (!cases[i].port->recv.wait(config.timeout_ms)) {
        std::cerr << "[rank " << rank << " port " << cases[i].port->index
                  << "] receive path does not go idle, foreign traffic keeps arriving" << std::endl;
        MPI_Abort(MPI_COMM_WORLD, EXIT_FAILURE);
      }
      auto words = cases[i].port->recv.status();
      records[i].stale_frames = words[ethernet_flow_test::RX_FRAMES] + words[ethernet_flow_test::RX_FOREIGN];
    }
  }

  // Receivers start before any sender on every rank and port unless delayed, every port runs its case at the same time.
  // The warmup runs at full receive speed without pause expectations, the measured cases use the configuration.
  // A case sends packets times iterations messages in frames of size bytes, every message as the frames of message.
  std::vector<RankRecord> run_case(std::vector<PortCase> &cases, uint32_t size, const Message &message,
                                   uint32_t packets, uint32_t iterations, bool measured) {
    std::vector<RankRecord> records(cases.size());
    const uint32_t frames = packets * iterations * message.frames;
    for (size_t i = 0; i < cases.size(); i++) {
      const PortCase &c = cases[i];
      RankRecord &record = records[i];
      record.rank = uint32_t(rank);
      record.port = c.port->index;
      record.non_member = c.recv && !c.member ? 1 : 0;
      record.read_interval = measured ? config.rx_interval : 1;
      record.expect_pause = measured ? config.expect_pause : 0;
      record.tolerate_link_errors = measured && config.tolerate_link_errors ? 1 : 0;
      record.acknowledged = measured && config.ack_mode() != ethernet_flow_test::ACK_NONE ? 1 : 0;
      record.role = (c.send ? ROLE_SEND : 0) | (c.recv ? ROLE_RECV : 0);
      record.size = size;
      record.message_bytes = message.bytes;
      record.message_frames = message.frames;
      record.packets = packets;
      record.iterations = iterations;
      record.expected_frames = c.expected;
      record.clock_hz = clock_hz;
    }

    // Only the measured cases of the latency mode acknowledge, the warmup and the drain run without.
    const uint32_t ack_mode = measured ? config.ack_mode() : ethernet_flow_test::ACK_NONE;
    drain(cases, records);
    for (PortCase &c : cases) c.port->mac.reset_counters();
    auto start_receivers = [&] {
      for (size_t i = 0; i < cases.size(); i++) {
        PortCase &c = cases[i];
        if (c.recv)
          c.port->recv.start(MacAddress::unicast(rank, c.port->index),
                             c.member ? MacAddress::group(c.port->index) : MacAddress::other_group(c.port->index),
                             config.ethertype, message.frame_bytes, c.expected, config.capture_beats,
                             cycles(config.idle_timeout_ms), PATTERN_SEED, records[i].read_interval, ack_mode,
                             message.frames, message.last_bytes, c.second_group);
      }
    };
    // Multicast sources identify ports because both streams originate on rank zero.
    auto start_senders = [&] {
      for (PortCase &c : cases)
        if (c.send)
          c.port->send.start(c.dst, MacAddress::unicast(rank, c.port->index), config.ethertype, message.frame_bytes,
                             frames, measured && config.mode == "multicast" ? c.port->index : uint32_t(rank),
                             PATTERN_SEED, measured ? config.gap_frames : 0, config.gap_cycles,
                             ack_mode, cycles(config.idle_timeout_ms), message.frames, message.last_bytes);
    };
    // A delayed receiver starts after the senders, so the frames wait until flow control holds the senders.
    const uint32_t rx_delay_ms = measured ? config.rx_delay_ms : 0;
    MPI_Barrier(MPI_COMM_WORLD);
    if (rx_delay_ms == 0) {
      start_receivers();
      MPI_Barrier(MPI_COMM_WORLD);
      std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    auto start = std::chrono::steady_clock::now();
    start_senders();
    if (rx_delay_ms != 0) {
      std::this_thread::sleep_for(std::chrono::milliseconds(rx_delay_ms));
      start_receivers();
    }
    for (size_t i = 0; i < cases.size(); i++) {
      PortCase &c = cases[i];
      RankRecord &record = records[i];
      const bool send_ok = !c.send || c.port->send.wait(config.timeout_ms);
      const bool recv_ok = !c.recv || c.port->recv.wait(config.timeout_ms + config.idle_timeout_ms);
      record.send_timeout = send_ok ? 0 : 1;
      record.recv_timeout = recv_ok ? 0 : 1;
      if (c.send && send_ok) {
        auto words = c.port->send.status();
        std::copy(words.begin(), words.end(), record.tx);
      }
      if (c.recv && recv_ok) {
        auto words = c.port->recv.status();
        std::copy(words.begin(), words.end(), record.rx);
      }
    }
    const double elapsed_s = std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count();
    for (size_t i = 0; i < cases.size(); i++) {
      EthernetFlow &mac = cases[i].port->mac;
      RankRecord &record = records[i];
      record.host_elapsed_s = elapsed_s;
      record.mac = mac.counters();
      record.link = mac.link();
      record.mac_present = 1;
      record.pause = mac.rx_pause_enabled() || mac.tx_pause_enabled() ? mac.pause_priority() : PAUSE_OFF;
    }
    return records;
  }
};

template <typename Record> std::vector<Record> gather(const std::vector<Record> &records, int rank, int world) {
  const int bytes = int(records.size() * sizeof(Record));
  std::vector<Record> all(rank == 0 ? size_t(world) * records.size() : 0);
  MPI_Gather(records.data(), bytes, MPI_BYTE, all.data(), bytes, MPI_BYTE, 0, MPI_COMM_WORLD);
  return all;
}

bool any_timeout(const std::vector<RankRecord> &records) {
  for (const RankRecord &r : records)
    if (r.send_timeout || r.recv_timeout) return true;
  return false;
}

} // namespace

int main(int argc, char *argv[]) {
  MPI_Init(&argc, &argv);
  int rank = 0, world = 1;
  MPI_Comm_rank(MPI_COMM_WORLD, &rank);
  MPI_Comm_size(MPI_COMM_WORLD, &world);

  Configuration config(argc, argv);
  const bool emulation = std::getenv("XCL_EMULATION_MODE") != nullptr;
  const bool loopback = world == 1;
  if (config.check_vlan_isolation && loopback) {
    if (rank == 0) std::cerr << "check-vlan-isolation needs at least two ranks" << std::endl;
    MPI_Finalize();
    return EXIT_FAILURE;
  }
  if (world > int(ethernet_flow_test::MAX_SOURCES)) {
    std::cerr << "the validation supports at most " << ethernet_flow_test::MAX_SOURCES << " ranks" << std::endl;
    MPI_Abort(MPI_COMM_WORLD, EXIT_FAILURE);
  }

  const std::string device_id =
      emulation ? std::string("0") : config.device.empty() ? std::to_string(local_rank_in_node()) : config.device;
  xrt::device device(device_id);
  xrt::xclbin xclbin(config.xclbin_path);
  xrt::uuid uuid = device.load_xclbin(xclbin);
  uint32_t clock_hz = kernel_clock_hz(xclbin);
  const bool clock_known = clock_hz != 0;
  if (!clock_known) clock_hz = DEFAULT_CLOCK_HZ;
  std::cout << "[rank " << rank << "] device " << device_id
            << (emulation ? "" : " at " + device.get_info<xrt::info::device::bdf>()) << " kernel clock "
            << clock_hz / 1000000 << " MHz" << (clock_known ? "" : " assumed") << std::endl;

  // The emulated MACs register their ports while the links come up.
  std::vector<std::unique_ptr<Port>> ports;
  for (uint32_t index : config.ports) ports.push_back(std::make_unique<Port>(index, device, uuid));
  // Every port starts from the build defaults, configure applies the FEC and the loopback with one core reset and then the own address.
  // The own address becomes the pause source and restarts the link, so the link wait follows it.
  // Flow control holds for the warmup and every case, a switch with priority flow control needs its lossless priority.
  // The filter passes the own address, warmup broadcasts and configured multicast groups.
  const Roles roles = assign_roles(config.mode, rank, world, loopback, config.group_members);
  const bool multicast_all_ports = config.mode == "multicast" && config.group_members == 0 && !config.multicast_per_port && !loopback;
  for (auto &port : ports) {
    ethernet_flow::Settings settings;
    settings.address = MacAddress::unicast(uint32_t(rank), port->index).value();
    if (roles.member)
      for (uint32_t group_port : config.ports)
        if (multicast_all_ports || group_port == port->index)
          settings.groups.push_back(MacAddress::group(group_port).value());
    settings.filter = config.rx_filter;
    settings.loopback = config.pma_loopback;
    settings.fec = config.fec;
    if (config.pause == "off") {
      settings.rx_pause = false;
      settings.tx_pause = false;
    } else if (!config.pause.empty()) {
      settings.pause_priority = config.pause == "global" ? ethernet_flow::PAUSE_GLOBAL : std::stoi(config.pause);
    }
    if (config.max_frame) settings.max_frame = config.max_frame;
    port->mac.configure(settings);
  }
  std::vector<LinkRecord> link_records;
  int down = 0;
  for (auto &port : ports) {
    const bool up = port->mac.wait_for_link(20000);
    const bool fec = port->mac.fec() != ethernet_flow::Fec::none;
    LinkRecord link{uint32_t(rank), port->index, fec ? 1u : 0u, port->mac.link()};
    std::cout << "[rank " << rank << " port " << port->index << "] mac "
              << MacAddress::unicast(rank, port->index).to_string() << " link " << (up ? "up" : "down")
              << " fec=" << ethernet_flow::fec_name(port->mac.fec()) << " rx_aligned=" << link.link.rx_aligned
              << " rx_hi_ber=" << link.link.rx_hi_ber << " rx_local_fault=" << link.link.rx_local_fault
              << " rx_remote_fault=" << link.link.rx_remote_fault << std::endl;
    link_records.push_back(link);
    if (!up) down++;
  }
  std::vector<LinkRecord> links = gather(link_records, rank, world);
  int any_down = 0;
  MPI_Allreduce(&down, &any_down, 1, MPI_INT, MPI_SUM, MPI_COMM_WORLD);
  if (rank == 0) {
    std::ofstream out(config.link_csv_path);
    print_link_csv(out, links.data(), int(links.size()));
  }
  if (any_down) {
    if (rank == 0) std::cerr << any_down << " port(s) without link" << std::endl;
    MPI_Finalize();
    return EXIT_FAILURE;
  }
  if (config.check_link) {
    MPI_Finalize();
    return EXIT_SUCCESS;
  }

  for (auto &port : ports) {
    EthernetFlow &mac = port->mac;
    const uint64_t pause_source = mac.pause_source();
    std::cout << "[rank " << rank << " port " << port->index << "] pause "
              << (mac.rx_pause_enabled() || mac.tx_pause_enabled() ? EthernetFlow::pause_name(mac.pause_priority())
                                                                   : "off")
              << " from " << MacAddress{uint32_t(pause_source >> 32), uint32_t(pause_source)}.to_string()
              << ", receive filter " << (config.rx_filter ? "on" : "off")
              << (config.rx_filter && roles.member ? ", group member" : "") << ", frame limit " << mac.max_frame()
              << " bytes" << std::endl;
  }

  Benchmark benchmark{config, rank, world, clock_hz};

  // Every rank broadcasts so the switch learns all source addresses before the measurement, then sends to the
  // next rank, because the switch floods frames for an address it has not learned yet to every port and a
  // flooded frame shows up on a third rank.
  // A switch port starts forwarding a few seconds after link up and learning lags behind forwarding, so the
  // rounds repeat until both checks pass on every rank or the warmup timeout expires.
  // The ports warm up one after another, so the broadcasts of one plane meet only receivers of that plane.
  if (!loopback) {
    for (auto &port : ports) {
      const auto start = std::chrono::steady_clock::now();
      const MacAddress next = MacAddress::unicast(uint32_t((rank + 1) % world), port->index);
      unsigned rounds = 0;
      bool complete = false;
      double elapsed_s = 0.0;
      while (true) {
        std::vector<PortCase> broadcast_case{
            {port.get(), MacAddress::broadcast(), true, true, true, uint32_t(world - 1) * config.warmup_frames}};
        std::vector<PortCase> unicast_case{{port.get(), next, true, true, true, config.warmup_frames}};
        const Message warmup = Message::single(WARMUP_FRAME_BYTES);
        RankRecord broadcast =
            benchmark.run_case(broadcast_case, WARMUP_FRAME_BYTES, warmup, config.warmup_frames, 1, false)[0];
        RankRecord unicast =
            benchmark.run_case(unicast_case, WARMUP_FRAME_BYTES, warmup, config.warmup_frames, 1, false)[0];
        rounds++;
        print_summary(std::cout, "warmup-broadcast", broadcast);
        print_summary(std::cout, "warmup-unicast", unicast);
        if (broadcast.send_timeout || broadcast.recv_timeout || unicast.send_timeout || unicast.recv_timeout) {
          std::cerr << "[rank " << rank << " port " << port->index << "] warmup kernel timed out" << std::endl;
          MPI_Abort(MPI_COMM_WORLD, EXIT_FAILURE);
        }
        elapsed_s = std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count();
        // A flooded unicast frame arrives at a third rank, its filter drops it or its receiver counts it as foreign.
        const bool learned = broadcast.ok() && unicast.ok() && unicast.rx[ethernet_flow_test::RX_FOREIGN] == 0 &&
                             unicast.mac.rx_filtered_frames == 0;
        // All ranks must take the same decision, so the incomplete and expired flags are combined collectively.
        int flags[2] = {learned ? 0 : 1, elapsed_s * 1000.0 >= config.warmup_timeout_ms ? 1 : 0}, any[2];
        MPI_Allreduce(flags, any, 2, MPI_INT, MPI_MAX, MPI_COMM_WORLD);
        complete = any[0] == 0;
        if (complete || any[1]) break;
        std::this_thread::sleep_for(std::chrono::milliseconds(WARMUP_RETRY_MS));
      }
      std::cout << "[rank " << rank << " port " << port->index << "] warmup "
                << (complete ? "complete" : "incomplete") << " after " << rounds << " round(s), " << std::fixed
                << std::setprecision(1) << elapsed_s << " s" << std::endl;
    }
  }

  std::ofstream csv;
  if (rank == 0) {
    csv.open(config.csv_path);
    print_csv_header(csv);
  }
  int failures = 0, timeouts = 0;
  // Both directions require delivery within the sending VLAN and silence on the other ports.
  const std::vector<uint32_t> active_ports =
      config.check_vlan_isolation ? config.ports : std::vector<uint32_t>{config.ports.front()};
  for (uint32_t size : config.sizes) {
    for (const Message &message : config.messages_for(size)) {
      for (uint32_t packets : config.packets) {
        for (uint32_t active_port : active_ports) {
          const uint32_t sources = config.check_vlan_isolation ? uint32_t(world - 1) :
                                   multicast_all_ports ? uint32_t(config.ports.size()) : roles.sources;
          const uint64_t expected =
              (config.check_vlan_isolation || (roles.recv && roles.member))
                  ? uint64_t(packets) * config.iterations * message.frames * sources : 0;
          if (expected > 0xffffffffull) {
            std::cerr << "the expected receive frame count must fit 32 bits" << std::endl;
            MPI_Abort(MPI_COMM_WORLD, EXIT_FAILURE);
          }
          std::vector<PortCase> cases;
          for (auto &port : ports) {
            if (config.check_vlan_isolation) {
              const bool active = port->index == active_port;
              cases.push_back({port.get(), MacAddress::broadcast(), active, true, active,
                               active ? uint32_t(expected) : 0});
              continue;
            }
            const uint32_t dst_port = config.cross_ports ? 1 - port->index : port->index;
            const MacAddress dst =
                roles.group ? MacAddress::group(dst_port) : MacAddress::unicast(roles.dst_rank, dst_port);
            const MacAddress second_group = multicast_all_ports && roles.member && config.ports.size() == 2
                                                ? MacAddress::group(1 - port->index) : MacAddress{};
            cases.push_back({port.get(), dst, roles.send, roles.recv, roles.member, uint32_t(expected), second_group});
          }
          const std::string label = config.check_vlan_isolation
                                        ? config.label + "_" + std::to_string(active_port) : config.label;
          std::vector<RankRecord> records = benchmark.run_case(cases, size, message, packets, config.iterations, true);
          for (const RankRecord &record : records) print_summary(std::cout, label, record);
          std::vector<RankRecord> all = gather(records, rank, world);
          int timeout = any_timeout(records) ? 1 : 0, timeout_count = 0;
          MPI_Allreduce(&timeout, &timeout_count, 1, MPI_INT, MPI_SUM, MPI_COMM_WORLD);
          if (rank == 0) {
            for (const RankRecord &r : all) {
              print_csv_row(csv, label, config.mode, world, r);
              if (!r.ok()) failures++;
            }
            csv.flush();
          }
          if (timeout_count) {
            timeouts++;
            break;
          }
        }
        if (timeouts) break;
      }
      if (timeouts) break;
    }
    if (timeouts) break;
  }
  int status = EXIT_SUCCESS;
  if (timeouts) status = EXIT_FAILURE;
  MPI_Bcast(&failures, 1, MPI_INT, 0, MPI_COMM_WORLD);
  if (status == EXIT_SUCCESS && config.strict && failures) status = 2;
  if (rank == 0)
    std::cout << "results in " << config.csv_path << ", " << failures << " failing rows"
              << (timeouts ? ", stopped after a kernel timeout" : "") << std::endl;
  MPI_Finalize();
  return status;
}
