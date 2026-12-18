# EthernetFlow

EthernetFlow provides Ethernet streams with flow control, receive address filtering and monitoring for FPGA applications.
The CMAC integration supplies Vitis kernels for the Alveo U280, the DCMAC integration supplies a TaPaSCo plugin for the Alveo V80.
Both reuse the common RTL and the layer 2 [benchmark kernels](benchmarks/kernels).

The [CI evaluation](https://pc2-ci.pages.git.uni-paderborn.de/fpga/ethernetflow) reports benchmark results and hardware resource usage.

| Integration | MAC | Application stream | Host and tools |
| --- | --- | --- | --- |
| Alveo U280 with Vitis | CMAC at 100G per port. | 512 bits. | It uses C++ with XRT 2.16 for hardware, hw_emu and sw_emu. |
| Alveo V80 with TaPaSCo | DCMAC 2.5 or 3.0 at 200G per port. | 1024 bits. | It uses Rust with TaPaSCo for hardware and Xsim for simulation, with Vivado 2024.2.2 or 2025.1. |

![Block diagram](images/block_diagram.drawio.svg)

## Contents

- [Features](#features)
- [Quick start](#quick-start)
- [Stream interface](#stream-interface)
- [HLS helpers](#hls-helpers)
- [Host API](#host-api)
- [Build parameters](#build-parameters)
- [Behavior](#behavior)
- [Register map](#register-map)
- [DCMAC design](#dcmac-design)
- [Repository, testbenches and CI](#repository-testbenches-and-ci)

## Features

EthernetFlow provides one application stream pair per physical port.
Both MAC integrations share packet FIFOs, clock crossings, register slices, receive filtering, frame guards, padding and application monitoring.

Flow control supports pause generation from receive FIFO occupancy and honors received pause at frame boundaries.
The default priority is PFC priority three, each port has one queue.

The receive filter accepts the own address, enabled broadcast traffic and joined multicast groups.
The frame guards drop or terminate frames that exceed the configured limit or available receive storage.

## Quick start

The Make, CMake, link and C++ examples below target CMAC with Vitis and XRT 2.16.
For DCMAC, use the [TaPaSCo integration guide](integrations/tapasco/README.md).

### Make

```make
ETHERNET_FLOW_DIR := /path/to/EthernetFlow
ETHERNET_FLOW_BUILD_DIR := $(CURDIR)/build/ethernet-flow
ETHERNET_FLOW_PLATFORM := xilinx_u280_gen3x16_xdma_1_202211_1
include $(ETHERNET_FLOW_DIR)/ethernet_flow.mk

CXXFLAGS += -std=c++17 -I$(XILINX_XRT)/include $(ETHERNET_FLOW_INCLUDE)
LDFLAGS  += -L$(XILINX_XRT)/lib -lxrt_coreutil -luuid

my_host: my_host.cpp $(ETHERNET_FLOW_HEADERS)
	$(CXX) -o $@ $< $(CXXFLAGS) $(LDFLAGS)

my_kernel.xo: my_kernel.cpp $(ETHERNET_FLOW_FRAME_HEADER)
	v++ --compile --target hw --platform $(ETHERNET_FLOW_PLATFORM) $(ETHERNET_FLOW_INCLUDE) --kernel my_kernel --output $@ $<

my_design.xclbin: $(ETHERNET_FLOW_XOS_HW) my_kernel.xo link.cfg
	v++ --link --target hw --platform $(ETHERNET_FLOW_PLATFORM) --config link.cfg --output $@ \
	    $(firstword $(ETHERNET_FLOW_XOS_HW)) my_kernel.xo
```

| Variable | Use |
| --- | --- |
| `ETHERNET_FLOW_XOS_HW`, `ETHERNET_FLOW_XOS_HW_EMU` | Kernels of both ports, link the ones you use |
| `ETHERNET_FLOW_XO_SW_EMU` | The pipe kernel that replaces both ports in sw_emu |
| `ETHERNET_FLOW_SWITCH`, `ETHERNET_FLOW_TOPOMUX` | Software switch and topology launcher of the emulation |
| `ETHERNET_FLOW_DPI_SRC` | DPI-C source the hw_emu link needs through `--vivado.prop "fileset.sim_1.{xsim.compile.xsc.more_options}={<path>}"` |
| `ETHERNET_FLOW_INCLUDE` | Include flag of the host API and the [HLS helpers](#hls-helpers) |
| `ETHERNET_FLOW_HEADER` | Path of the public host header. |
| `ETHERNET_FLOW_HEADERS`, `ETHERNET_FLOW_FRAME_HEADER` | Host and kernel header prerequisites. |

The targets `ethernet_flow_hw`, `ethernet_flow_hw_emu`, `ethernet_flow_sw_emu` and `ethernet_flow_switch` run the library Makefile with the [build parameters](#build-parameters).

### CMake

```cmake
set(ETHERNET_FLOW_DIR "/path/to/EthernetFlow")
list(APPEND CMAKE_MODULE_PATH "${ETHERNET_FLOW_DIR}/cmake")
find_package(EthernetFlow REQUIRED)

target_link_libraries(my_host PRIVATE EthernetFlow::host)
ethernet_flow_build_hw()
```

`find_package(EthernetFlow)` defines `EthernetFlow::host`, the kernel paths and the functions `ethernet_flow_build_hw()`, `ethernet_flow_build_hw_emu()`, `ethernet_flow_build_sw_emu()` and `ethernet_flow_build_switch()`.
The kernels build in `${CMAKE_BINARY_DIR}/ethernet-flow` unless `ETHERNET_FLOW_BUILD_DIR` says otherwise.
The host requires C++17 and the consumer links XRT itself.

Kernels take the HLS helpers with `-I${ETHERNET_FLOW_INCLUDE_DIR}` in their `v++ --compile` command and depend on `ETHERNET_FLOW_FRAME_HEADER`.

### Link configuration

```ini
[connectivity]
nk=ethernet_flow_0:1:ethernet_flow_0
slr=ethernet_flow_0:SLR2
stream_connect=my_sender.tx:ethernet_flow_0.tx_axis
stream_connect=ethernet_flow_0.rx_axis:my_receiver.rx
connect=io_clk_qsfp0_refclka_00:ethernet_flow_0/gt_refclk_0
connect=ethernet_flow_0/gt_port:io_gt_qsfp0_00
connect=ethernet_flow_0/init_clk:ii_level0_wire/ulp_m_aclk_freerun_ref_00
```

Port 1 uses the same lines with `1` and `qsfp1`.
hw_emu needs only the `nk`, `slr` and `stream_connect` lines.
sw_emu uses the same streams with this kernel declaration.

```ini
nk=ethernet_flow_sw_emu:2:ethernet_flow_sw_emu_0.ethernet_flow_sw_emu_1
```

### Host

```cpp
#include <EthernetFlow.hpp>

ethernet_flow::EthernetFlow port(0, device, uuid);

ethernet_flow::Settings settings;
settings.address = 0x020000000001;
settings.groups = {0x030000000001};
port.configure(settings);
if (!port.wait_for_link(20000)) throw std::runtime_error("link down");

// Run the application kernels.

ethernet_flow::Counters counters = port.counters();
for (const std::string &problem : counters.problems()) std::cerr << problem << std::endl;
```

## Stream interface

Both application streams run in the application clock and carry at most one beat per cycle.
CMAC uses 64 byte beats, DCMAC uses 128 byte beats.

| Signal | Width | Meaning |
| --- | --- | --- |
| `tdata` | 512 or 1024 | Frame bytes, byte 0 in bits 7:0 |
| `tkeep` | 64 or 128 | Valid bytes of the last beat |
| `tlast` | 1 | Last beat of a frame |
| `tuser` | 1 | Error mark, valid at the last beat |
| `tvalid`, `tready` | 1 each | Handshake |

### Frames

- A frame starts with the destination address and ends before the frame check sequence, the MAC adds it on transmit and removes it on receive.
- The application writes its own source address, the kernel does not insert it and counts frames whose source is not the own address.
- A switch learns source addresses within each VLAN and floods unknown destinations to that VLAN, where receive filters discard frames for other addresses.
- An initial frame, for example a broadcast, teaches the switch the port's source address before peers send to it.
- VLAN tags pass unchanged in both directions.
- Every nonfinal beat carries a full beat of data, only the final beat may be partial.
- The final `tkeep` must contain contiguous ones starting at byte zero and must not be empty.

### Lengths

- A transmitted frame shorter than 60 bytes is padded with zero bytes, so received frames always hold at least 60 bytes and carry their own length if it matters.
- A transmitted frame longer than the limit of `set_max_frame`, 9216 bytes by default, ends at the limit with the error mark and its rest is dropped.
- The supported receive limit is 9596 frame bytes excluding FCS, the PC2 Ethernet switch forwards frames up to 9216 bytes.

### Error mark

- On receive the mark flags a frame with a bad or stomped frame check sequence and a frame the RX FIFO had to cut, its data is not trustworthy.
- On transmit the mark makes the MAC send the frame with a bad frame check sequence, so the application can abort a frame it already started.

### Timing

- The receive stream has no backpressure into the MAC, the RX FIFO absorbs the difference and requests pause frames before it fills.
- The CMAC 512 bit interface needs at least 196 MHz for nominal 100G data bandwidth, frame boundaries and application stalls also constrain throughput.
- DCMAC throughput depends on frame length and both stream widths, see [buffering and throughput](reference/dcmac-design.md#buffering-and-throughput).
- Send only after `wait_for_link` returned true.
- Configuration changes that reset a port require stopped application and peer traffic, the host backend documents which operations flush its FIFOs.

### Placement

- CMAC kernels sit in the SLR of the QSFP cages, SLR2 on the U280, so their stream endpoints belong there as well.
- Both streams pass a register slice at the kernel boundary, so every path between the application and the kernel starts or ends at a register, at the cost of one kernel cycle in each direction.

## HLS helpers

`EthernetFlowFrame.hpp` in the include directory of the host API serves HLS kernels on the streams.
The helpers take beats of any width from 128 bits on, so they also serve the wider streams of faster MACs, functions without a beat argument default to 512 bits.

| Helpers | Use |
| --- | --- |
| `stream_word`, `basic_stream_word<W>` | The stream word of this kernel, an `ap_axiu<512, 1, 0, 0>`, and of a stream of W bits |
| `put_header`, `put_destination`, `put_source`, `put_ethertype` | Write the header fields into the first beat of a frame |
| `get_destination`, `get_source`, `get_ethertype`, `is_group` | Read the header fields and tell group addresses from unicast ones |
| `put_lane`, `get_lane`, `FIRST_FREE_LANE` | Little endian 32 bit lanes of a beat, lane 4 is the first one behind the header |
| `beats_for_bytes`, `last_keep`, `keep_for_bytes`, `keep_bytes`, `byte_mask` | Beats and keeps of a frame of a given length |
| `frame`, `deframe` | Put the header in front of a payload that starts at byte 0 or take it off |

- An address is the 48 bit value with the first byte on the wire most significant, like in the host API.
- The host passes the own address of `Settings` and the destinations to the kernel as arguments.
- `frame` and `deframe` move one frame per call at one beat per cycle, every call fills the pipeline anew, which costs a few cycles per frame.
- Adding the 14 byte Ethernet header requires another beat when the final payload beat has fewer than 14 unused bytes.
- The payload of a received frame below 60 bytes ends with the padding of its transmitter, so short messages carry their own length.

```cpp
#include <EthernetFlowFrame.hpp>

// A frame built beat by beat carries its own fields behind the header.
ethernet_flow::stream_word first;
first.data = 0;
ethernet_flow::put_header(first.data, destination, own_address, 0x88B5);
ethernet_flow::put_lane(first.data, ethernet_flow::FIRST_FREE_LANE, sequence);
```

A payload streamed from memory gets its header on the way out and loses it on the way in.

```cpp
ethernet_flow::frame(payload, tx, destination, own_address, 0x88B5);
ethernet_flow::deframe(rx, received, destination, source, ethertype);
```

## Host API

The C++ `EthernetFlow` object drives one CMAC port, its methods work the same in hw, hw_emu and sw_emu.
The constructor checks the identification and the interface version of the kernel and throws for any other version.

| Group | Methods |
| --- | --- |
| Setup | `configure(Settings)`, `reset_configuration()`, `wait_for_link(ms)`, `reset_core()`, `reset_counters()` |
| Identification | `port()`, `mac()` with the MAC kind, line rate, stream width, FEC modes and lanes, `build()` with the build parameters |
| Link and MAC | `link()`, `fec()`, `set_fec(Fec)`, `loopback()`, `set_loopback(bool)`, `max_frame()`, `set_max_frame(bytes)` |
| Flow control | `set_rx_pause(bool)`, `set_tx_pause(bool)`, `set_pause_priority(PAUSE_GLOBAL or 0 to 7)`, `set_pause_timing(quanta, refresh)`, `pause_source()`, `set_pause_source(address)` |
| Receive filter | `set_address(address)`, `join_group(address)`, `leave_group(address)`, `groups()`, `set_broadcast(bool)`, `set_all_groups(bool)`, `set_filter(bool)` |
| Monitoring | `counters()`, `counter(word)`, `counter64(word)`, `fifo_status()`, `print_configuration()`, `print_link_status()`, `print_counters()` |
| CMAC only | `cmac_attribute(address)`, `set_cmac_attribute(address, value)` |
| Emulation | `request_shutdown()`, `wait_for_shutdown()`, `shutdown()` |

### Settings and resets

- `configure` starts from `reset_configuration`, applies the FEC and the loopback with one core reset, sets the own address as pause source and opens the receive filter last.
- `reset_configuration` returns every setting to its build default, the registers keep their values between applications otherwise.
- An unset optional of `Settings` keeps the build default, `pause_priority` takes `PAUSE_GLOBAL` or a priority from 0 to 7.
- An `address` of zero keeps the own address of the build, so a port built with `OWN_ADDRESS_<port>` filters and pauses with it without host configuration.

### Addresses

- An address is the 48 bit value with the first byte on the wire most significant.
- The own address also becomes the source of the pause frames, because switches drop frames with an all zero source.

### Counters

- `Counters` is plain data, so applications can copy and gather it as bytes.
- `problems()` lists every nonzero counter that cost, damaged or misdirected a frame, `healthy()` is true while that list is empty.
- `frames_with_errors()`, `link_events()`, `bip_errors()` and `framing_errors()` sum the related counters.
- 64 bit counters are read with a stable high word, all counters run since the last counter reset.

### Backends

`XrtRegisters` accesses a compute unit through `xrt::ip`, `SwEmuRegisters` runs the pipe kernel and emulates its registers.
In sw_emu the counters read zero and the link stays up while its pipes exist.
Inject another `Registers` implementation through `EthernetFlow(std::unique_ptr<Registers>, port)` for a custom transport.
Define `ETHERNET_FLOW_NO_XRT` consistently throughout the program to omit XRT headers and libraries.

The C++ controller accepts register version one, the [Rust host](host/rust/tapasco/README.md) implements DCMAC version two.
The [shared core bindings](reference/register-map.md#c-shared-core-bindings) describe native port ownership and serialized access across ports on one core.

## Build parameters

These parameters configure the CMAC library build.
DCMAC defaults and constraints are described in the [design reference](reference/dcmac-design.md).

The library Makefile takes the parameters as they are named here, `ethernet_flow.mk` and `FindEthernetFlow.cmake` take them with the prefix `ETHERNET_FLOW_`, for example `ETHERNET_FLOW_RX_FIFO_SIZE`.
The build stops on values that cannot work, such as a pause threshold above the room of the RX FIFO.

| Parameter | Default | Meaning |
| --- | --- | --- |
| `BOARD` | `u280` | It selects the board file under `boards` with device, MAC sites, transceivers and clocks. |
| `PLATFORM` | From the board. | It selects the Vitis platform and must match the application link. |
| `RX_FIFO_SIZE` | `131072` | It sets RX storage in bytes, a power of two from 32768 to 4194304. |
| `TX_FIFO_SIZE` | `32768` | It sets TX storage in bytes, a power of two from 32768 to 4194304 that holds the maximum transmit limit twice. |
| `RX_FILTER_GROUPS` | `32` | It sets the receive filter capacity from 1 to 64 group addresses. |
| `FEC` | `rs528` | It selects `none` or `rs528` at reset. |
| `PAUSE_PRIORITY` | `3` | It selects `global` or a PFC priority from 0 to 7 at reset. |
| `MAX_FRAME` | `9216` | It sets the transmit limit from 64 to 16383 bytes excluding FCS at reset. |
| `RX_FILTER` | `1` | It enables address filtering at reset, `0` passes every frame. |
| `OWN_ADDRESS_0`, `OWN_ADDRESS_1` | `0` | They set the own unicast address of port 0 and port 1 at reset, for example `0x020000000001`, which the filter accepts and the pause frames carry as source, `0` leaves the port without one. |
| `PAUSE_QUANTA` | `65535` | It sets the requested pause duration in units of 512 bit times. |
| `PAUSE_REFRESH` | `32767` | It sets the repeat interval below `PAUSE_QUANTA` while a pause request remains active. |
| `RX_FIFO_PROG_FULL` | Depth / 2. | It sets the occupancy in beats that requests pause, leaving room for two maximum frames. |
| `RX_FIFO_PROG_EMPTY` | Depth / 8. | It sets the occupancy in beats below which pause is released. |

The host can change FEC, pause, frame limits and filter settings at runtime, FIFO sizing and thresholds require synthesis.

The board file sets `PART`, `CMAC_CORE_<n>`, `GT_GROUP_<n>`, `GT_REF_CLK` and `INIT_CLK`, the fragments do not forward them.

## Behavior

### Flow control

- The RX FIFO requests a pause of the configured class when its fill reaches `RX_FIFO_PROG_FULL` and releases it below `RX_FIFO_PROG_EMPTY`.
- The MAC sends the pause frames, repeats them every `PAUSE_REFRESH` quanta and sends a zero quanta frame on release.
- A received pause frame stops the transmitter at the next frame boundary, in global mode every class stops it, with a priority only that priority and global pause.
- A request holds for at least 16 MAC cycles as the MAC requires, a new class takes effect between two requests.
- CMAC measurements through the PC2 Ethernet switch observed up to 592 receive beats after a request at 9000 bytes, the default CMAC FIFO leaves 1024 beats above the request.
- A switch never forwards pause frames, it pauses its own senders when its buffer for a port fills, so a receiver that stops reading stops every sender of that priority.
- The PC2 switch classifies untagged frames into the port's priority, which must match the configured lossless PFC priority.

### Receive filter

- The filter decides at the first beat of a frame in the MAC receive clock, before the RX FIFO.
- A frame enters when its destination is the own address, broadcast while accepted, any group while all groups are accepted, or a joined group.
- Every other frame is dropped at line rate and counted as filtered, so flooded and foreign traffic never fills the FIFO or requests a pause.
- A change applies from the next frame on.

### Frame guards

- The MAC receiver has no ready signal, so the RX FIFO accepts a frame only when a frame of 9600 bytes fits at its first beat, otherwise it drops the whole frame and counts it.
- A frame that loses a beat after others entered ends with a marked beat of one zero byte and counts as cut, so the receiver never sees two frames merged.
- The TX guard ends a frame at the transmit limit with the error mark and drops its rest.
- The TX FIFO holds the largest transmit limit twice, so the MAC starts a frame only after its last beat arrived and never runs out of data within a frame.

### Monitoring

- The kernel counts the frames and stalled cycles of its streams, the largest fill of both FIFOs, frames cut at the transmit limit, frames delivered with the error mark and transmitted frames whose source is not the own address.
- CMAC exposes packet, byte, address class, error and pause statistics in its common counter map, DCMAC uses a separate native register aperture.
- BIP-8 and sync header errors per PCS lane measure bit errors without FEC even on an idle link, with FEC the corrected and uncorrected codewords and the symbol errors per lane do.
- A link event counts every change of a link status into its bad state, so a link that dropped during a run shows even when it came back.
- Every counter lives in the clock domain of its source and reaches the registers as a snapshot.

### Emulation

This section describes the CMAC Vitis emulation backends.
DCMAC validation uses standalone Xsim testbenches and FPGA hardware, it has no TaPaSCo hardware emulation backend.

- Both emulation kernels exchange beats through named pipes laid out by [topomux](https://github.com/pc2/topomux), the tool that also configures the optical switch.
- The port of instance `i` on rank `r` writes `rank{r}/link_i{i}_tx` under `ETHERNET_FLOW_PIPE_DIR` and reads `rank{r}/link_i{i}_rx`.
- A pipe record carries one beat, 64 data bytes, 8 keep bytes and 4 flag bytes with the last beat and the error mark, `include/ethernet_flow_pipe.h` defines it.
- The software switch learns source addresses, forwards learned unicast frames to their port and floods the others, lets frames wait in front of a slow port and passes marked frames with their mark.
- It models priority flow control on priority 3, `--pfc-priority` selects another priority and `--no-pfc` a switch without flow control.
- The hw_emu stub sends pause frames when the request of the kernel changes and after every refresh, a quanta lasts one beat.
- The sw_emu kernel pads, filters and limits frames like the kernel and discards received pause frames.

The benchmark [emulation runner](benchmarks/host/xrt/README.md#run) shows the loopback, direct, switch and pair topologies in both emulation targets.
For example, create a loopback topology for one port on one FPGA.

```fish
tools/topomux loopback 1 --links-per-fpga 1 --backend emulation --base-dir build/links | bash -e
```

## Register map

### CMAC version one

The [CMAC register reference](reference/register-map.md#cmac-version-one) defines control, filtering, DRP access and the 185 word counter bank.

### DCMAC version two

The [DCMAC register reference](reference/register-map.md#dcmac-version-two) defines port controls and the 32 word counter bank.
Native MAC, PCS and FEC registers occupy a separate aperture shared by each core's ports.

## DCMAC design

The [design reference](reference/dcmac-design.md) covers coupled 200G framing, segment conversion, buffering, flow control and runtime constraints for DCMAC 2.5 and 3.0.
It explains why some frame lengths cannot sustain line rate and why the native backpressure threshold must be zero.

### Initialization and resets

Stop application and peer traffic before reconfiguring a port and serialize native accesses across ports sharing a core.
The [initialization contract](reference/dcmac-design.md#initialization-and-resets) defines port flushes, reset ordering and receive recovery.
The [TaPaSCo integration guide](integrations/tapasco/README.md) covers platform wiring, the [Rust host guide](host/rust/tapasco/README.md) covers commands.

## Repository, testbenches and CI

| Path | Purpose |
| --- | --- |
| `rtl`, `boards` | They define shared datapaths, MAC adapters and board resources. |
| `include`, `ethernet_flow.mk`, `cmake` | They expose application headers and build entry points. |
| [Integrations](integrations/README.md), [host libraries](host/README.md) | They separate hardware toolflows from runtime device access. |
| [Benchmarks](benchmarks/README.md), [tests](tests/README.md) | They provide traffic applications and component checks. |
| `ci`, `analysis` | They define cached pipeline steps and the evaluation book. |

### Standalone build

Load the CMAC Vitis environment with XRT 2.16 before building.

```fish
make ethernet_hw ethernet_hw_emu ethernet_sw_emu ethernet_switch BUILD_DIR=build
```

One CMAC IP and one kernel are built per QSFP port, because the MAC site and the transceivers differ per port.

### Testbenches

Testbenches run in Xsim, CMAC targets also provide a `_gui` variant.

| Target | Verifies |
| --- | --- |
| `run_control_s_axi_tb` | AXI-Lite protocol, register map, reset values and the configuration reset |
| `run_padding_tb` | Padding of short frames |
| `run_pause_tb` | Pause request thresholds and the transmit gate |
| `run_filter_tb` | Receive address filter and the error mark through it |
| `run_tx_guard_tb` | Transmit limit, the error mark and backpressure of the TX guard |
| `run_register_slice_tb` | Order, throughput and reset of the stream register slice |
| `run_link_tb` | Link bring up sequence |
| `run_drp_tb` | DRP bridge against the simulation model of the CMAC |
| `run_hw_emu_tb` | hw_emu kernel top through the pipe stub in loopback, with aborted and cut frames |
| `run_io_tb` | Shared packet FIFOs, independent clocks, frame admission and error termination |
| `run_dcmac_tb` | Legal segmented framing, receive gaps, transmit stalls, pause, reset and the receive backlog bound |
| `run_dcmac_io_tb` | DCMAC adapters with the shared packet FIFOs and independent application and MAC clocks |
| `run_dcmac_pause_tb` | Shared DCMAC pause request and acknowledgement routing |
| `run_dcmac_port_tb` | Complete DCMAC port datapath, control registers, filtering and counters |

The shared padding, filter, transmit guard and IO tests accept `STREAM_TEST_WIDTH=512` or `1024`.
The [TaPaSCo benchmark guide](benchmarks/device/tapasco/README.md) describes DCMAC device builds and direct cable validation.

### CI

[`.gitlab-ci.yml`](.gitlab-ci.yml) uses the pinned `hpc-ci-component` with Noctua2 runners for U280 and Otus runners for V80.
Builds and runs have separate content keys, host or test changes can reuse an unchanged bitstream.
`HPC_CI_ON_CACHE_HIT=skip` reuses successful results even on job retries, remembered failures are retried.

| Jobs | Work |
| --- | --- |
| `check:host` | It builds the C++ host, runs HLS and RTL simulations and checks scripts and matrices. |
| `emu-build`, `emu-run` | They build and exercise CMAC software and hardware emulation. |
| `hw-build`, `hw-run` | They synthesize the U280 image and run the selected hardware matrix. |
| `dcmac-check`, `dcmac-host` | They validate DCMAC RTL and block designs and build and test the Rust host. |
| `dcmac-build`, `dcmac-run` | They synthesize DCMAC 2.5 and 3.0 images and run the cable benchmark profiles. |
| `eval`, `pages` | They collect results and publish the evaluation book. |

The default U280 matrix uses three cards on `n2fpga01` with fixed switch cabling and PFC priority 3.
All port 0 links share one access VLAN and all port 1 links share another, the isolation case checks delivery within each group and no traffic between them.
The [XRT benchmark guide](benchmarks/host/xrt/README.md#switch-vlans) documents switch commands and the selectable shared VLAN profile.

DCMAC hardware runs require the cable topology in the [TaPaSCo integration guide](integrations/tapasco/README.md#platform-components) and are disabled by default.
Its precheck remains active to supply cached results and diagnostics to evaluation, checks and builds remain enabled.
When enabled, both DCMAC versions run functional coverage, version 3.0 also runs performance and continuous transfers with RS544 and PFC priority 3.
FEC disabled operation still requires hardware validation.

| Variable | Default | Effect |
| --- | --- | --- |
| `PC2_HW_RUN_MATRIX` | `ci/matrix/hw-run.txt` | It selects the U280 matrix, use `ci/matrix/hw-run-shared-vlan.txt` for a shared VLAN. |
| `SKIP_DCMAC_RUN` | `true` | It disables DCMAC hardware execution, set it to `false` with compatible cabling. |
| `SKIP_HW` | Unset. | Setting it to `true` skips hardware builds, runs and evaluation. |
| `SKIP_HW_RUN` | Unset. | Setting it to `true` skips hardware runs and evaluation while keeping image builds. |

Commit markers `[skip hw]` and `[skip hw-run]` have the corresponding effects.

### Evaluation

The [published book](https://pc2-ci.pages.git.uni-paderborn.de/fpga/ethernetflow) reports delivery, throughput, latency, flow control, link health, resource usage and timing, including unavailable results and failure diagnostics.
[ci/render-analysis.sh](ci/render-analysis.sh) tests the result readers and renders [analysis](analysis) with Quarto and Julia.
`ETHERNET_FLOW_RESULTS_FILE` selects the collected result index, `ETHERNET_FLOW_ANALYSIS_CACHE` selects the cache, `ETHERNET_FLOW_JULIA_DEPOT` and `ETHERNET_FLOW_UV_CACHE` override its language caches.
