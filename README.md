# EthernetFlow

EthernetFlow provides Ethernet streams with flow control, receive address filtering and monitoring for FPGA applications.
The CMAC integration supplies Vitis kernels for the Alveo U280, the DCMAC integration supplies a TaPaSCo plugin for the Alveo V80.
Both reuse the common RTL and the layer 2 [benchmark kernels](benchmarks/kernels).

The [CI evaluation](https://pc2-ci.pages.git.uni-paderborn.de/fpga/ethernetflow) shows the frame loss, throughput, latency, flow control, link state, resource usage and timing of the latest validation run, [`analysis/`](analysis) holds its sources.

| Integration | MAC | Application stream | Host and validation |
| --- | --- | --- | --- |
| Alveo U280 with Vitis | CMAC at 100G per port. | 512 bits. | C++ with XRT 2.16, hardware, hw_emu and sw_emu. |
| Alveo V80 with TaPaSCo | DCMAC 2.5 or 3.0 at 200G per port. | 1024 bits. | Rust with TaPaSCo and standalone Xsim, hardware validated with Vivado 2024.2.2 and 2025.1. |

The DCMAC 2.5 V80 image has passed routed timing and direct cable traffic, flow control, recovery and soak tests on all four ports.
The native FEC disabled configuration and the complete runtime settings sweep still require hardware validation.

DCMAC 3.0 passes block design validation, standalone Xsim, full implementation and the direct cable benchmark suite with Vivado 2025.1.
The extended suite and soak remain unvalidated with DCMAC 3.0.

The CMAC environment remains on XRT 2.16.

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

The [C++ host API](#host-api) controls CMAC through XRT.
The [TaPaSCo Rust host](host/rust/tapasco/README.md) controls DCMAC through platform component registers.
CMAC supports Vitis software and hardware emulation, DCMAC uses standalone Xsim testbenches.

## Quick start

The Make, CMake, link and C++ examples below target CMAC with Vitis and XRT 2.16.
For DCMAC, use the [TaPaSCo integration guide](integrations/tapasco/README.md).

### Make

```make
ETHERNET_FLOW_DIR := /path/to/EthernetFlow
ETHERNET_FLOW_BUILD_DIR := $(CURDIR)/build/ethernet-flow
include $(ETHERNET_FLOW_DIR)/ethernet_flow.mk

CXXFLAGS += -std=c++17 -I$(XILINX_XRT)/include $(ETHERNET_FLOW_INCLUDE)
LDFLAGS  += -L$(XILINX_XRT)/lib -lxrt_coreutil -luuid

my_host: my_host.cpp $(ETHERNET_FLOW_HEADERS)
	$(CXX) -o $@ $< $(CXXFLAGS) $(LDFLAGS)

my_kernel.xo: my_kernel.cpp $(ETHERNET_FLOW_FRAME_HEADER)
	v++ --compile --target hw --platform $(PLATFORM) $(ETHERNET_FLOW_INCLUDE) --kernel my_kernel --output $@ $<

my_design.xclbin: $(ETHERNET_FLOW_XOS_HW) my_kernel.xo link.cfg
	v++ --link --target hw --platform $(PLATFORM) --config link.cfg --output $@ \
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
The consumer links XRT itself.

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
- A switch learns the port of an address from the source of the frames it receives and sends frames for unknown addresses to every port, where the receive filters drop them.
- Until a port has sent, frames for it load the links of every port, so an application sends first, for example a broadcast.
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
- DCMAC throughput depends on frame length and both stream widths, see [buffering and throughput](#buffering-and-throughput).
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

### Addresses

- An address is the 48 bit value with the first byte on the wire most significant.
- The own address also becomes the source of the pause frames, because switches drop frames with an all zero source.

### Counters

- `Counters` is plain data, so applications can copy and gather it as bytes.
- `problems()` lists every nonzero counter that cost, damaged or misdirected a frame, `healthy()` is true while that list is empty.
- `frames_with_errors()`, `link_events()`, `bip_errors()` and `framing_errors()` sum the related counters.
- 64 bit counters are read with a stable high word, all counters run since the last counter reset.

### Backends

- `XrtRegisters` drives a compute unit through `xrt::ip`, `SwEmuRegisters` runs the sw_emu pipe kernel and emulates the register map.
- Any other `Registers` implementation passes to `EthernetFlow(std::unique_ptr<Registers>, port)`, for example for a compute unit with another name or a platform without XRT.
- In sw_emu the counters read zero, the link is up while the pipes of the port exist and the CMAC attributes live in the object.

`MacCore` owns a native MAC register aperture, `MacPort` binds a native port to that shared core.
The optional third constructor argument of `EthernetFlow` accepts a `MacPort`, `mac_port()` returns that binding.
The physical port remains the second constructor argument, it is independent of the native port number.

Calls sharing a core must be serialized, shared core resets require coordination across all its ports.
Releasing a binding never resets the shared core.

Define `ETHERNET_FLOW_NO_XRT` consistently throughout a program to use custom register transports without XRT headers or libraries.

The following bindings describe the two connectors on the second DCMAC of the V80 integration.
The native transport is supplied by the platform runtime.

```cpp
auto core = std::make_shared<ethernet_flow::MacCore>(
    ethernet_flow::MacKind::dcmac, 1, std::move(native_registers));
auto port2 = ethernet_flow::MacPort::from_backend_info(core, 0x102);
auto port3 = ethernet_flow::MacPort::from_backend_info(core, 0x100);
```

Read these binding values from each port's common register at `0x048`, connector order does not determine native port order.

These types prepare shared ownership for DCMAC, the C++ controller still accepts only register version one.
Native DCMAC configuration and version two status and counter decoding are required before constructing a working C++ DCMAC controller.

The [TaPaSCo Rust host](host/rust/tapasco/README.md) provides the working DCMAC controller with corresponding settings, link, filter and counter operations.
The host backends share configuration concepts, their register versions and native MAC control remain distinct.

## Build parameters

These parameters configure the CMAC library build.
DCMAC defaults and constraints are described in [DCMAC design](#dcmac-design).

The library Makefile takes the parameters as they are named here, `ethernet_flow.mk` and `FindEthernetFlow.cmake` take them with the prefix `ETHERNET_FLOW_`, for example `ETHERNET_FLOW_RX_FIFO_SIZE`.
The build stops on values that cannot work, such as a pause threshold above the room of the RX FIFO.

### Platform

Set these when you link for another card.

| Parameter | Default | Meaning |
| --- | --- | --- |
| `BOARD` | `u280` | Board file under `boards/` with the part, the platform, the MAC sites, the transceivers and the clocks |
| `PLATFORM` | from the board | Platform of the `v++` link, it must match the application |

### Sizing

Set these when the defaults do not fit the traffic.

| Parameter | Default | Meaning |
| --- | --- | --- |
| `RX_FIFO_SIZE` | `131072` | RX FIFO in bytes, a power of two, it holds what arrives after a pause request |
| `TX_FIFO_SIZE` | `32768` | TX FIFO in bytes, a power of two from 32768, which holds the largest transmit limit twice |
| `RX_FILTER_GROUPS` | `32` | Group entries of the receive filter, 1 to 64 |

### Reset defaults

The host changes these at run time.

| Parameter | Default | Meaning |
| --- | --- | --- |
| `FEC` | `rs528` | FEC at reset, `none` or `rs528` |
| `PAUSE_PRIORITY` | `3` | Pause class at reset, `global` or a priority from 0 to 7, the PC2 Ethernet switch runs priority 3 lossless |
| `MAX_FRAME` | `9216` | Transmit limit in bytes without the frame check sequence, 64 to 16383 |
| `RX_FILTER` | `1` | `1` drops every frame until the host accepts addresses, `0` passes every frame |
| `PAUSE_QUANTA` | `65535` | Pause time a sent pause frame asks for in units of 512 bit times |
| `PAUSE_REFRESH` | `32767` | Quanta after which a held pause request repeats its frame, below `PAUSE_QUANTA` |

### Expert

| Parameter | Default | Meaning |
| --- | --- | --- |
| `RX_FIFO_PROG_FULL` | depth / 2 | RX FIFO fill in beats that requests a pause, two maximum frames must fit above it |
| `RX_FIFO_PROG_EMPTY` | depth / 8 | RX FIFO fill in beats that releases the pause |

The board file sets `PART`, `CMAC_CORE_<n>`, `GT_GROUP_<n>`, `GT_REF_CLK` and `INIT_CLK`, the fragments do not forward them.

## Behavior

### Flow control

- The RX FIFO requests a pause of the configured class when its fill reaches `RX_FIFO_PROG_FULL` and releases it below `RX_FIFO_PROG_EMPTY`.
- The MAC sends the pause frames, repeats them every `PAUSE_REFRESH` quanta and sends a zero quanta frame on release.
- A received pause frame stops the transmitter at the next frame boundary, in global mode every class stops it, with a priority only that priority and global pause.
- A request holds for at least 16 MAC cycles as the MAC requires, a new class takes effect between two requests.
- CMAC measurements through the PC2 Ethernet switch observed up to 592 receive beats after a request at 9000 bytes, the default CMAC FIFO leaves 1024 beats above the request.
- A switch never forwards pause frames, it pauses its own senders when its buffer for a port fills, so a receiver that stops reading stops every sender of that priority.
- A switch with priority flow control ignores global pause and gives untagged frames the priority of their port, which must be the lossless priority.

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

| Address | Register | Content |
| --- | --- | --- |
| `0x000` | id | `0x45464c57`, the characters EFLW |
| `0x004` | version | Interface version of the register map and the counter layout, 1 |
| `0x008` | mac | MAC kind, line rate, stream width, supported FEC modes |
| `0x00c` | layout | PCS lanes, FEC lanes, counter words |
| `0x010` | reset | Bit 0 holds the core in reset, writing bit 1 returns every setting to its build default |
| `0x014` | counter reset | Bit 0 clears every counter |
| `0x018` | configuration | FIFO depths, hardware emulation, pause class, filter groups and FEC at reset |
| `0x01c` | fifo thresholds | RX FIFO request and release thresholds in beats |
| `0x020` | link status | Receiver state, faults, reset done, GT power good, enables, pause state, RS-FEC state |
| `0x024` | control | Loopback, honor received pause, request pause, priority, priority flow control |
| `0x028` | pause timing | Pause quanta and refresh |
| `0x02c` | fifo status | FIFO threshold flags |
| `0x030` | drp command | Bits 9:0 CMAC attribute address, bit 16 write, a write starts the access |
| `0x034` | drp write data | Bits 15:0 data of the next write |
| `0x038` | drp status | Bits 15:0 data of the last read, bit 31 busy |
| `0x03c` | drp reset | Bit 0 holds the CMAC in its DRP reset while attributes change |
| `0x040` | fec | FEC mode, `0` none, `1` RS(528,514), `2` RS(544,514), the MAC takes it with a core reset |
| `0x044` | max frame | Transmit limit in bytes without the frame check sequence |
| `0x100` | filter | Enable, accept broadcast, accept every group |
| `0x104` | own address | Low word with the last four bytes, high word with the first two bytes |
| `0x110` | group table | Two words per entry like the own address, bit 31 of the high word marks the entry valid |
| `0x400` | counters | 185 words, see `CounterWord` in the host header |

The DRP rows of PG203 for `CTL_TX_DA_PPP` are wrong, the simulation model of the CMAC puts it at 0x18 to 0x1a.

### DCMAC version two

DCMAC uses the same common register addresses with the differences below.
Native MAC control and PCS, FEC and MAC statistics occupy a separate aperture shared by the ports of each DCMAC.
Native fields follow the register workbook linked from the [DCMAC 2.5 register space](https://docs.amd.com/r/2.5-English/pg369-dcmac/Register-Space).

| Address | Meaning |
| --- | --- |
| `0x004` | The register version is two. |
| `0x008` | The MAC kind is two, the line rate is 200G and the application width is 1024 bits. |
| `0x00c` | The common counter bank contains 32 words, native lane statistics use the separate aperture. |
| `0x010` | Bit zero resets this EthernetFlow port and flushes its native channels. |
| `0x020` | Bits 14 through 18 report transmit enable, honored pause, outgoing pause request, received stop request and drained transmitter. |
| `0x024` | Bit zero enables transmission, reset leaves it disabled, bits two through seven retain the pause controls. |
| `0x030` to `0x03c` | The CMAC DRP interface is inactive, loopback control is also inactive. |
| `0x040` | The value is the RS544 build default, actual FEC configuration must be read from the native DCMAC mode registers. |
| `0x048` | Bits 7:0 identify the native port, bits 15:8 identify the shared MAC core. |
| `0x04c` | Bit zero advertises host control of the GT receive reset. |
| `0x050` | Bit zero holds the physical port's GT receive datapaths in reset when the capability is present. |
| `0x054` | Bits 3:0 report receive reset completion, bits 7:4 report transmit reset completion. |

The common counters occupy 32 words starting at 0x400, with lower words first for 64 bit values.

| Word | Width | Meaning |
| --- | --- | --- |
| 0 | 64 | Application transmitted frames. |
| 2 | 64 | Application received frames. |
| 4 | 64 | Application transmit wait cycles. |
| 6 | 32 | Transmit FIFO maximum occupancy in beats. |
| 7 | 32 | Oversized transmitted frames. |
| 8 | 32 | Application received frames marked with an error. |
| 9 | 32 | Transmitted frames with a foreign source address. |
| 10 | 64 | Native transmitted frames. |
| 12 | 64 | Native received frames. |
| 14 | 64 | Dropped received frames. |
| 16 | 64 | Filtered received frames. |
| 18 | 32 | Cut received frames. |
| 19 | 32 | Receive FIFO maximum occupancy in beats. |
| 20 | 32 | Outgoing pause requests. |
| 21 | 32 | Honored receive pauses. |
| 22 | 64 | Transmit cycles spent paused. |
| 24 | 32 | Maximum received beats during an outgoing pause request. |
| 25 | 64 | Native transmitted bytes excluding FCS. |
| 27 | 64 | Native received bytes excluding FCS. |
| 29 to 31 | 32 | Reserved words. |

MAC counters cross as coherent snapshots, individual host reads do not freeze the entire counter bank.
The maximum received beats during a pause request measures traffic throughout the asserted request, it does not directly measure peer reaction latency.
Native PCS, FEC and MAC statistics remain in the separate DCMAC aperture.

## DCMAC design

### IP versions

The integration supports DCMAC 2.5 with Vivado 2024.2 and DCMAC 3.0 with Vivado 2025.1.
Both use the same coupled 200G framing, FEC configuration and native register workbook.

The transmitter requires immediate `tready` backpressure and a zero `AXIS_TAF_BP_THRESH` value at native register 0x034.
For DCMAC 3.0, `USE_AXIS_ALMOSTFULL_INDICATION` is zero and `ENABLE_ALL_PORTS` is zero.

The host checks the native threshold before stopping or resetting a port.
Shared core initialization can set this threshold to zero only when every mapped transmitter on the core is disabled and has stopped at a frame boundary.
It verifies the register readback and leaves port configuration and resets unchanged.

### Stream conversion

#### Native layout

The adapters support coupled, nonchannelized 200G ports of DCMAC 2.5 and 3.0.
With two 200G links per core, native port resources zero and one form the first link, resources two and three form the second, resources four and five are unused.
All four used resources remain enabled, FEC and pause are configured for the combined links through native ports zero and two.
Companion ports one and three do not represent additional Ethernet links.

The native interface carries four 128 bit segments per MAC cycle, the ordinary AXI stream carries 1024 bits.
Both adapters run in the MAC AXI clock, packet FIFOs cross to the application clock.
Frames exclude FCS and carry their error mark on the final segment or beat.
Channelized operation and 400G ports are outside this interface contract.

The block design wrappers expose individual native segment and GT status pins, segment zero and GT lane zero occupy the least significant packed bits.
The shared wrapper groups pause controls by native port index and flushes both native channels belonging to a 200G port together.
Unused pause channels are tied low, unused channel flush inputs follow the platform startup reset.

#### Legal segment patterns

The transmit and receive segmented AXI sections of PG369 versions 2.5 and 3.0 define the legal framing patterns.
A fresh frame starts in segment zero, another start within a cycle immediately follows an end.
Frames occupy at least four segments, so a cycle contains at most one start and one end.
Enabled segments have no gaps, unused trailing segments follow a frame end.
RX may insert invalid cycles inside a frame and provides no backpressure.

#### Receive assembler

The RX assembler accepts every native cycle through a 64 byte input register and stores sixteen segments in four register banks.
It emits up to eight segments per cycle and stops at the first frame end.
At most eleven segments remain after consumption, so four incoming segments fit without depending on the current output decision.

Each bank accepts at most one write and supplies at most two reads per cycle, separate read and write pointers avoid moving retained data.
Registered bank reads and output assembly each take one MAC cycle and accept a new selection every cycle.
Framing metadata advances with the payload through the 128 byte bank read registers and 128 byte output register.

The shared FIFO admission stage holds another 128 byte beat and reserves room for its pending write.
The [finite state check](tests/rtl/tcl/check_dcmac_rx_patterns.tcl) verifies the receive backlog bound under the guide constraints.

#### Transmit serializer

The TX serializer holds two 128 byte beats and a 64 byte output register.
It emits the lower and upper halves of each beat, omitting the upper half of a final beat containing at most 64 bytes.
Each frame starts in segment zero, trailing segments remain disabled.
The packet FIFO supplies every started frame without gaps, prefetching maintains continuous transmission within a frame.

Every offered transfer remains stable until the immediate DCMAC ready handshake accepts it.
A pause prevents new frame scheduling and is acknowledged only after the active frame and offered transfer have drained.
The shared pause controller registers each port's stop and acknowledgement decisions, its polled output keeps the acknowledgement and port identifier aligned.

#### Application interfaces

Application TX ingress and RX egress use register slices that register payload, framing, valid and ready with skid storage for stalls.

The common application monitor counts frames, wait cycles, FIFO occupancy and application errors for both MACs.
The DCMAC native stream monitor registers accepted transfer metadata before byte arithmetic, frame and byte increments advance together.
Reset and counter clear discard pending increments.

### Buffering and throughput

The default RX FIFO contains 1024 beats or 128 KiB, the TX packet FIFO contains 256 beats or 32 KiB.
RX pause asserts at 512 beats and releases at 128 beats.
Receive admission reserves 75 beats for 9600 bytes and three additional beats for count latency and the pending write.

FIFO capacity counts allocated beats, including unused bytes in final beats.
Pause headroom must cover the frame rate, peer response time and pipeline occupancy, lossless congestion handling requires the peer to honor the selected pause class.

The application clock must sustain packet beat rate as well as payload bandwidth.
At 200G, 129 byte frames excluding FCS need about 326.8 million application beats per second, including Ethernet preamble and interpacket gap.
Each frame occupies two 128 byte beats, so even 300 MHz cannot sustain that pattern indefinitely.

The transmitter uses ceil(L / 64) native transfers for L frame bytes, unused trailing segments also constrain packet rate.
The integration makes no guarantee of line rate for every frame length.

The runtime supports transmit limits from 64 to 9596 bytes excluding FCS and native receive limits from 177 to 9600 bytes including FCS.
Larger native limits require reviewing the receive reservation and benchmark constraints.
The default transmit limit is 9216 bytes, the default native receive limit is 9600 bytes.

### Runtime configuration

Runtime settings include the own MAC address, multicast groups, receive filter controls, FEC, independent pause receive and transmit enables, pause priority, pause timing and frame limits.
FIFO depths and occupancy thresholds are synthesis parameters.
The application supplies ordinary Ethernet headers, changing the own address does not rewrite transmitted headers.

Native TX and RX FEC mode registers support RS544 and disabled FEC for this integration.
The Port FEC Modes section of PG369 versions 2.5 and 3.0 requires a port reset after changing FEC.
The common FEC register reports only the build default and does not configure the native MAC.

Disabled FEC still requires PCS alignment and packet integrity checks, FEC codeword statistics are inactive.
Link compatibility without FEC on the current 200G transceiver configuration remains unvalidated.

PFC priority three is enabled throughout the default runtime sweep.
The datapath has one queue per port, a received pause for the selected priority stops that queue.
Global pause is also supported by the implementation and is honored with the selected PFC priority.

Independent transmit and receive pause enables control pause generation and pause handling.
Native pause quanta, refresh and source addresses must stay consistent with the common settings.

Pause packets use destination 01:80:c2:00:00:01 and the configured local source address in separate native global and priority pause registers.
Both control and pause classifiers require that destination, EtherType 0x8808 and opcode 0x0001 for global pause or 0x0101 for PFC.
Recognized control packets terminate inside DCMAC, as described in the Pause Operation section of PG369 versions 2.5 and 3.0.

Direct writes to the common pause timing register alone do not reconfigure native timers.

### Initialization and resets

Native register accesses must be serialized across ports sharing a DCMAC, shared core resets affect all its ports.
Port configuration requires stopped application and peer traffic and flushes the selected EthernetFlow FIFOs.

Both native channels of a 200G port remain flushed and held in TX and RX SerDes reset during configuration.
TX SerDes reset releases first, TX_INIT must assert within one second before channel flush releases, RX SerDes reset releases last.
This sequence follows the Reset Port Description and Startup Procedures sections of PG369 versions 2.5 and 3.0.

Initialization programs native pause classification, source addresses, timers and acknowledgement processing.
The host verifies native FEC, every pause quanta field and both pause source addresses against the requested settings.

The platform supplies startup clocks and resets, optional GT receive reset control supports link recovery.
A native receive core reset affects every port sharing that core, it requires stopped traffic on all affected ports.

The [TaPaSCo guide](integrations/tapasco/README.md) describes platform wiring and discovery, the [Rust host guide](host/rust/tapasco/README.md) describes configuration and recovery commands.

## Repository, testbenches and CI

```text
EthernetFlow/
├── rtl/core/
├── rtl/mac/{cmac_usplus,dcmac,stub}/
├── include/
├── boards/
├── integrations/{vitis,tapasco}/
├── host/cpp/{common,xrt}/
├── host/rust/{common,tapasco}/
├── benchmarks/kernels/
├── benchmarks/device/{vitis,tapasco}/
├── benchmarks/host/{xrt,tapasco}/
├── tests/{rtl,hls,host,integrations}/
├── tools/
├── ci/
└── analysis/
```

[Integrations](integrations/README.md) package hardware for Vitis or connect it to TaPaSCo.
[Host libraries](host/README.md) separate register control from XRT and TaPaSCo device access.

[Benchmarks](benchmarks/README.md) combine shared traffic kernels with platform device designs and runtime applications.
[Tests](tests/README.md) check those components without a deployed benchmark image.

The root Makefile, Make fragment, CMake finder and public headers remain entry points for applications.
A future VRT integration can reuse the RTL and register interfaces without depending on Vitis or XRT.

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

CI validates CMAC on Noctua2 and DCMAC on Otus through the pinned PC2 `hpc-ci-component`.
Every step is content addressed and a cached result skips its Slurm job.

- `check:host` builds the validation host, runs the C simulations of the kernels and the HLS helpers and the testbenches, compiles the switch and the sw_emu kernel and validates the scripts, matrices and the resource collector.
- `emu-build` and `emu-run` build and run the emulation images, `hw-build` synthesizes the validation image and `hw-run` runs the hardware matrix.
- CMAC keeps XRT 2.16 and the Noctua2 runners, its maximum length soak uses transceiver loopback to avoid the switch limit.
- `dcmac-check` runs shared RTL and DCMAC testbenches and four port block design validation with Vivado 2024.2 and 2025.1 before synthesis.
- `dcmac-host` tests and packages the Rust host separately from the images, host changes do not invalidate synthesis.
- `dcmac-build` runs the HLS C simulations and synthesizes DCMAC 2.5 and 3.0 on the normal partition with eight cores, the jobs use `otus-slurm` and their prechecks use `otus-shell`.
- `dcmac-run` reloads each image and checks its embedded timestamp and Vivado version, every run requests the FPGA partition and node `fpga1607` exclusively.
- Both DCMAC versions run functional coverage, version 3.0 also measures latency, message throughput and continuous transfers.
- Both platforms use FEC and PFC priority 3 enabled, each continuous transfer sends 4,294,967,295 frames of 9596 bytes per transmitter.
- Cases with `FIXED_LINKS=1` run on the node in `PC2_FIXED_LINKS_NODES` inside the reservation `PC2_FIXED_LINKS_RESERVATION`, one at a time.
- `eval` runs on `otus-shell`, reads Noctua2 results through `/scratch-n2` and Otus results from `/scratch`, then renders one book into `public` for `pages`.
- The book retains failure diagnostics and lists unavailable jobs without treating them as successful tests.
- `SKIP_HW=true` or `[skip hw]` skips the hardware stages, `SKIP_HW_RUN=true` or `[skip hw-run]` skips only the runs and the evaluation.
- `SKIP_DCMAC_RUN` defaults to `true` and disables DCMAC hardware execution, set it to `false` to enable it with compatible cabling.
- The DCMAC precheck remains active to supply its result index for evaluation, U280 runs and DCMAC checks and builds remain enabled.

### Evaluation

The evaluation renders the collected results with Quarto and Julia.

- `analysis/index.qmd` loads the collected results through `analysis/results.jl` and includes the benchmark sections from `analysis/*.qmd`, plots come from `analysis/plots.jl`.
- `analysis/dcmac.jl` loads the TaPaSCo CSV files, command statuses and routed device utilization, the book exports the measurements and their producing jobs as CSV files.
- The page covers link state, traffic patterns, frame and message latency, frame sizes, gaps between bursts, burst depth, flow control, the soak, resource usage, timing and clock domain crossings.
- `ci/collect-resources.py` reads the routed utilization of every compute unit from the system metadata of each collected xclbin with `xclbinutil` and `parse-vitis-report` into `kernel-resources.json`.
- The hardware link runs `benchmarks/device/vitis/tcl/report_cores.tcl` after routing, it reports every EthernetFlow core down to its submodules, the worst path per clock inside the core and through each interface, and the clock domain crossings.
- The collector adds these reports of every core to `kernel-resources.json`, the findings of Warning and Critical crossings stay in the extracted reports of the hardware build.
- `ci/render-analysis.sh` collects resources, tests both result readers and renders the book, `ETHERNET_FLOW_RESULTS_FILE` selects a collected `hpc-ci-results.json`.
- `ETHERNET_FLOW_ANALYSIS_CACHE` selects the writable Otus cache, `ETHERNET_FLOW_JULIA_DEPOT` and `ETHERNET_FLOW_UV_CACHE` can override its Julia and Python cache directories.
