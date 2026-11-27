#pragma once

#include <array>
#include <chrono>
#include <cstdint>
#include <string>
#include <thread>
#include <vector>

#include <xrt/xrt_bo.h>
#include <xrt/xrt_device.h>
#include <xrt/xrt_kernel.h>

#include "Configuration.hpp"
#include "protocol.hpp"

// xrt::run::wait sleeps for its whole timeout in hw_emu, so the host polls the command state against its own deadline.
inline bool wait_for_run(xrt::run &run, uint32_t timeout_ms) {
  const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(timeout_ms);
  while (true) {
    switch (run.state()) {
    case ERT_CMD_STATE_NEW:
    case ERT_CMD_STATE_QUEUED:
    case ERT_CMD_STATE_RUNNING:
    case ERT_CMD_STATE_SUBMITTED:
      break;
    default:
      return true;
    }
    if (std::chrono::steady_clock::now() >= deadline) return false;
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }
}

class SendKernel {
public:
  SendKernel(xrt::device &device, const xrt::uuid &uuid, uint32_t port)
      : kernel(device, uuid, "eth_send:{eth_send_" + std::to_string(port) + "}"),
        status_bo(device, ethernet_flow_test::TX_WORDS * sizeof(uint32_t), xrt::bo::flags::normal, kernel.group_id(1)) {}

  // The acknowledgement streams are kernel arguments 17 and 18, the link connects them.
  // Every message_frames frames form a message whose last frame carries last_bytes, zero keeps it at size.
  void start(MacAddress dst, MacAddress src, uint32_t ethertype, uint32_t size, uint32_t frames, uint32_t source,
             uint32_t seed, uint32_t gap_frames = 0, uint32_t gap_cycles = 0,
             uint32_t ack_mode = ethernet_flow_test::ACK_NONE, uint32_t ack_timeout_cycles = 0,
             uint32_t message_frames = 1, uint32_t last_bytes = 0) {
    run = xrt::run(kernel);
    run.set_arg(1, status_bo);
    run.set_arg(2, dst.hi);
    run.set_arg(3, dst.lo);
    run.set_arg(4, src.hi);
    run.set_arg(5, src.lo);
    run.set_arg(6, ethertype);
    run.set_arg(7, size);
    run.set_arg(8, frames);
    run.set_arg(9, source);
    run.set_arg(10, seed);
    run.set_arg(11, gap_frames);
    run.set_arg(12, gap_cycles);
    run.set_arg(13, ack_mode);
    run.set_arg(14, ack_timeout_cycles);
    run.set_arg(15, message_frames);
    run.set_arg(16, last_bytes ? last_bytes : size);
    run.start();
  }

  bool wait(uint32_t timeout_ms) { return wait_for_run(run, timeout_ms); }

  std::array<uint32_t, ethernet_flow_test::TX_WORDS> status() {
    std::array<uint32_t, ethernet_flow_test::TX_WORDS> words{};
    status_bo.sync(XCL_BO_SYNC_BO_FROM_DEVICE);
    status_bo.read(words.data(), sizeof words, 0);
    return words;
  }

private:
  xrt::kernel kernel;
  xrt::run run;
  xrt::bo status_bo;
};

class RecvKernel {
public:
  RecvKernel(xrt::device &device, const xrt::uuid &uuid, uint32_t port)
      : kernel(device, uuid, "eth_recv:{eth_recv_" + std::to_string(port) + "}"),
        capture_bo(device, ethernet_flow_test::CAPTURE_BEATS * ethernet_flow_test::DATA_BYTES, xrt::bo::flags::normal, kernel.group_id(1)),
        status_bo(device, ethernet_flow_test::RX_WORDS * sizeof(uint32_t), xrt::bo::flags::normal, kernel.group_id(2)) {}

  // The acknowledgement streams are kernel arguments 17 and 18, the link connects them.
  // Every message_frames frames form a message whose last frame carries last_bytes, zero keeps it at size.
  void start(MacAddress local, MacAddress group, uint32_t ethertype, uint32_t size, uint32_t expected_frames,
             uint32_t capture_beats, uint32_t idle_timeout_cycles, uint32_t seed, uint32_t read_interval = 1,
             uint32_t ack_mode = ethernet_flow_test::ACK_NONE, uint32_t message_frames = 1, uint32_t last_bytes = 0,
             MacAddress second_group = {}) {
    run = xrt::run(kernel);
    run.set_arg(1, capture_bo);
    run.set_arg(2, status_bo);
    run.set_arg(3, local.hi);
    run.set_arg(4, local.lo);
    run.set_arg(5, group.hi);
    run.set_arg(6, group.lo);
    run.set_arg(7, ethertype);
    run.set_arg(8, size);
    run.set_arg(9, expected_frames);
    run.set_arg(10, capture_beats);
    run.set_arg(11, idle_timeout_cycles);
    run.set_arg(12, seed);
    run.set_arg(13, read_interval);
    run.set_arg(14, ack_mode);
    run.set_arg(15, message_frames);
    run.set_arg(16, last_bytes ? last_bytes : size);
    run.set_arg(19, second_group.hi);
    run.set_arg(20, second_group.lo);
    run.start();
  }

  bool wait(uint32_t timeout_ms) { return wait_for_run(run, timeout_ms); }

  std::array<uint32_t, ethernet_flow_test::RX_WORDS> status() {
    std::array<uint32_t, ethernet_flow_test::RX_WORDS> words{};
    status_bo.sync(XCL_BO_SYNC_BO_FROM_DEVICE);
    status_bo.read(words.data(), sizeof words, 0);
    return words;
  }

  std::vector<uint8_t> capture(uint32_t beats) {
    std::vector<uint8_t> data(size_t(beats) * ethernet_flow_test::DATA_BYTES);
    if (!data.empty()) {
      capture_bo.sync(XCL_BO_SYNC_BO_FROM_DEVICE);
      capture_bo.read(data.data(), data.size(), 0);
    }
    return data;
  }

private:
  xrt::kernel kernel;
  xrt::run run;
  xrt::bo capture_bo;
  xrt::bo status_bo;
};
