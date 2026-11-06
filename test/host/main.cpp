#include <chrono>
#include <cstdlib>
#include <exception>
#include <fstream>
#include <iomanip>
#include <iostream>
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

struct Roles {
  bool send = false;
  bool recv = false;
  bool member = true;
  MacAddress dst;
  uint32_t sources = 1;
};

// A multicast receiver outside the configured members joins nothing and expects nothing.
Roles assign_roles(const std::string &mode, int rank, int world, bool loopback, uint32_t group_members) {
  Roles roles;
  if (loopback) {
    roles.send = roles.recv = true;
    roles.dst = mode == "multicast" ? MacAddress::group() : MacAddress::unicast(rank);
  } else if (mode == "unicast") {
    roles.send = rank == 0;
    roles.recv = rank == 1;
    roles.dst = MacAddress::unicast(1);
  } else if (mode == "bidir") {
    roles.send = roles.recv = true;
    roles.dst = MacAddress::unicast((rank + 1) % world);
  } else if (mode == "multicast") {
    roles.send = rank == 0;
    roles.recv = rank != 0;
    roles.member = rank != 0 && (group_members == 0 || uint32_t(rank) <= group_members);
    roles.dst = MacAddress::group();
  } else {
    roles.send = rank != 0;
    roles.recv = rank == 0;
    roles.dst = MacAddress::unicast(0);
    roles.sources = uint32_t(world - 1);
  }
  return roles;
}

struct Benchmark {
  const Configuration &config;
  int rank;
  int world;
  uint32_t clock_hz;
  SendKernel &send;
  RecvKernel &recv;
  EthernetFlow *mac;

  uint32_t cycles(uint32_t ms) const {
    uint64_t count = uint64_t(ms) * clock_hz / 1000u;
    return count > 0xffffffffull ? 0xffffffffu : uint32_t(count);
  }

  // Frames that arrive after a receiver exited wait in the FIFO in front of it and would count for the next
  // case, so the receiver swallows them until the stream stays idle.
  void drain(RankRecord &record) {
    recv.start(MacAddress::unicast(rank), MacAddress::group(), config.ethertype, WARMUP_FRAME_BYTES, 0, 0,
               cycles(config.drain_idle_ms), PATTERN_SEED);
    if (!recv.wait(config.timeout_ms)) {
      std::cerr << "[rank " << rank << "] receive path does not go idle, foreign traffic keeps arriving"
                << std::endl;
      MPI_Abort(MPI_COMM_WORLD, EXIT_FAILURE);
    }
    auto words = recv.status();
    record.stale_frames = words[ethernet_flow_test::RX_FRAMES] + words[ethernet_flow_test::RX_FOREIGN];
  }

  // Receivers start before any sender and both sides wait for their kernels.
  // The warmup runs at full receive speed without pause expectations, the measured cases use the configuration.
  RankRecord run_case(uint32_t size, uint32_t packets, uint32_t iterations, MacAddress dst, bool do_send,
                      bool do_recv, uint32_t expected_frames, bool measured = false, bool member = true) {
    RankRecord record;
    record.rank = uint32_t(rank);
    record.non_member = do_recv && !member ? 1 : 0;
    record.read_interval = measured ? config.rx_interval : 1;
    record.expect_pause = measured ? config.expect_pause : 0;
    record.role = (do_send ? ROLE_SEND : 0) | (do_recv ? ROLE_RECV : 0);
    record.size = size;
    record.packets = packets;
    record.iterations = iterations;
    record.expected_frames = expected_frames;
    record.clock_hz = clock_hz;
    const MacAddress local = MacAddress::unicast(rank);
    const uint32_t frames = packets * iterations;

    drain(record);
    if (mac) mac->reset_counters();
    MPI_Barrier(MPI_COMM_WORLD);
    if (do_recv)
      recv.start(local, member ? MacAddress::group() : MacAddress::other_group(), config.ethertype, size,
                 expected_frames, config.capture_beats, cycles(config.idle_timeout_ms), PATTERN_SEED,
                 record.read_interval);
    MPI_Barrier(MPI_COMM_WORLD);
    std::this_thread::sleep_for(std::chrono::milliseconds(1));

    auto start = std::chrono::steady_clock::now();
    if (do_send) send.start(dst, local, config.ethertype, size, frames, uint32_t(rank), PATTERN_SEED);
    const bool send_ok = !do_send || send.wait(config.timeout_ms);
    const bool recv_ok = !do_recv || recv.wait(config.timeout_ms + config.idle_timeout_ms);
    record.host_elapsed_s = std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count();
    record.send_timeout = send_ok ? 0 : 1;
    record.recv_timeout = recv_ok ? 0 : 1;

    if (do_send && send_ok) {
      auto words = send.status();
      std::copy(words.begin(), words.end(), record.tx);
    }
    if (do_recv && recv_ok) {
      auto words = recv.status();
      std::copy(words.begin(), words.end(), record.rx);
    }
    if (mac) {
      record.mac = mac->counters();
      record.link = mac->link();
      record.mac_present = 1;
      record.pause = mac->rx_pause_enabled() || mac->tx_pause_enabled() ? mac->pause_priority() : PAUSE_OFF;
    }
    return record;
  }
};

std::vector<RankRecord> gather(const RankRecord &record, int rank, int world) {
  std::vector<RankRecord> all(rank == 0 ? world : 0);
  MPI_Gather(&record, int(sizeof record), MPI_BYTE, all.data(), int(sizeof record), MPI_BYTE, 0, MPI_COMM_WORLD);
  return all;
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
            << clock_hz / 1000000 << " MHz" << (clock_known ? "" : " assumed") << " mac "
            << MacAddress::unicast(rank).to_string() << std::endl;

  // The emulated MAC registers its port while the link comes up.
  EthernetFlow mac(0u, device, uuid);
  // The Ethernet switch ports run without RS-FEC, so the setting is applied before the link comes up.
  if (config.rs_fec >= 0) mac.set_rs_fec(config.rs_fec == 1);
  const bool up = mac.wait_for_link(20000);
  LinkRecord link{uint32_t(rank), mac.rs_fec() ? 1u : 0u, mac.link()};
  std::cout << "[rank " << rank << "] link " << (up ? "up" : "down") << " rs_fec=" << link.rs_fec
            << " rx_aligned=" << link.link.rx_aligned << " rx_hi_ber=" << link.link.rx_hi_ber
            << " rx_local_fault=" << link.link.rx_local_fault << " rx_remote_fault=" << link.link.rx_remote_fault
            << std::endl;
  std::vector<LinkRecord> links(rank == 0 ? world : 0);
  MPI_Gather(&link, int(sizeof link), MPI_BYTE, links.data(), int(sizeof link), MPI_BYTE, 0, MPI_COMM_WORLD);
  int down = up ? 0 : 1, any_down = 0;
  MPI_Allreduce(&down, &any_down, 1, MPI_INT, MPI_SUM, MPI_COMM_WORLD);
  if (rank == 0) {
    std::ofstream out(config.link_csv_path);
    print_link_csv(out, links.data(), world);
  }
  if (any_down) {
    if (rank == 0) std::cerr << any_down << " rank(s) without link" << std::endl;
    MPI_Finalize();
    return EXIT_FAILURE;
  }
  if (config.check_link) {
    MPI_Finalize();
    return EXIT_SUCCESS;
  }

  // Flow control holds for the warmup and every case, a switch with priority flow control needs its lossless priority.
  if (config.pause == "off") {
    mac.set_rx_pause(false);
    mac.set_tx_pause(false);
  } else if (!config.pause.empty()) {
    mac.set_rx_pause(true);
    mac.set_tx_pause(true);
    mac.set_pause_priority(config.pause == "global" ? ethernet_flow::PAUSE_GLOBAL : std::stoi(config.pause));
  }
  std::cout << "[rank " << rank << "] pause "
            << (mac.rx_pause_enabled() || mac.tx_pause_enabled() ? EthernetFlow::pause_name(mac.pause_priority()) : "off")
            << std::endl;

  // The filter passes the own address, the warmup broadcasts and the test group of its members, nothing else.
  const Roles roles = assign_roles(config.mode, rank, world, loopback, config.group_members);
  if (config.rx_filter) {
    mac.set_address(MacAddress::unicast(uint32_t(rank)).value());
    mac.set_broadcast(true);
    if (roles.member) mac.join_group(MacAddress::group().value());
    mac.set_filter(true);
  } else {
    mac.set_filter(false);
  }
  std::cout << "[rank " << rank << "] receive filter " << (config.rx_filter ? "on" : "off")
            << (config.rx_filter && roles.member ? ", group member" : "") << std::endl;

  SendKernel send(device, uuid);
  RecvKernel recv(device, uuid);
  Benchmark benchmark{config, rank, world, clock_hz, send, recv, &mac};

  // Every rank broadcasts so the switch learns all source addresses before the measurement, then sends to the
  // next rank, because the switch floods frames for an address it has not learned yet to every port and a
  // flooded frame shows up as foreign on a third rank.
  // A switch port starts forwarding a few seconds after link up and learning lags behind forwarding, so the
  // rounds repeat until both checks pass on every rank or the warmup timeout expires.
  if (!loopback) {
    const auto start = std::chrono::steady_clock::now();
    const MacAddress next = MacAddress::unicast(uint32_t((rank + 1) % world));
    unsigned rounds = 0;
    bool complete = false;
    double elapsed_s = 0.0;
    while (true) {
      RankRecord broadcast = benchmark.run_case(WARMUP_FRAME_BYTES, config.warmup_frames, 1, MacAddress::broadcast(),
                                                true, true, uint32_t(world - 1) * config.warmup_frames);
      RankRecord unicast =
          benchmark.run_case(WARMUP_FRAME_BYTES, config.warmup_frames, 1, next, true, true, config.warmup_frames);
      rounds++;
      print_summary(std::cout, "warmup-broadcast", broadcast);
      print_summary(std::cout, "warmup-unicast", unicast);
      if (broadcast.send_timeout || broadcast.recv_timeout || unicast.send_timeout || unicast.recv_timeout) {
        std::cerr << "[rank " << rank << "] warmup kernel timed out" << std::endl;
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
    std::cout << "[rank " << rank << "] warmup " << (complete ? "complete" : "incomplete") << " after " << rounds
              << " round(s), " << std::fixed << std::setprecision(1) << elapsed_s << " s" << std::endl;
  }

  std::ofstream csv;
  if (rank == 0) {
    csv.open(config.csv_path);
    print_csv_header(csv);
  }
  int failures = 0, timeouts = 0;
  for (uint32_t size : config.sizes) {
    for (uint32_t packets : config.packets) {
      const uint32_t expected = roles.recv && roles.member ? packets * config.iterations * roles.sources : 0;
      RankRecord record = benchmark.run_case(size, packets, config.iterations, roles.dst, roles.send, roles.recv,
                                             expected, true, roles.member);
      print_summary(std::cout, config.label, record);
      std::vector<RankRecord> all = gather(record, rank, world);
      int timeout = record.send_timeout || record.recv_timeout ? 1 : 0, any_timeout = 0;
      MPI_Allreduce(&timeout, &any_timeout, 1, MPI_INT, MPI_SUM, MPI_COMM_WORLD);
      if (rank == 0) {
        for (const RankRecord &r : all) {
          print_csv_row(csv, config.label, config.mode, world, r);
          if (!r.ok()) failures++;
        }
        csv.flush();
      }
      if (any_timeout) {
        timeouts++;
        break;
      }
    }
    if (timeouts) break;
  }
  int status = EXIT_SUCCESS;
  if (timeouts) status = EXIT_FAILURE;
  MPI_Bcast(&failures, 1, MPI_INT, 0, MPI_COMM_WORLD);
  if (status == EXIT_SUCCESS && config.strict && failures) status = 2;
  if (rank == 0)
    std::cout << "results in " << config.csv_path << ", " << failures << " failing rank rows"
              << (timeouts ? ", stopped after a kernel timeout" : "") << std::endl;
  MPI_Finalize();
  return status;
}
