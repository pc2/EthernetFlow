# EthernetFlow

A ready to link 100G Ethernet kernel for Xilinx Alveo cards with flow control, a receive address filter, monitoring and full software and hardware emulation.
It works as a library in any Vitis project through Make or CMake and is validated by the layer 2 microbenchmarks in [`test/`](./test).
The [CI evaluation](https://pc2-ci.pages.git.uni-paderborn.de/fpga/ethernetflow) shows the frame loss, throughput, latency, flow control, link state, resource usage and timing of the latest validation run, [`analysis/`](analysis/) holds its sources.

Tested on the Alveo U280 with XRT 2.16.

![Block diagram](./images/block_diagram.drawio.svg)

## Contents

- [Features](#features)
- [Quick start](#quick-start)
- [Stream interface](#stream-interface)
- [HLS helpers](#hls-helpers)
- [Host API](#host-api)
- [Build parameters](#build-parameters)
- [Behavior](#behavior)
- [Register map](#register-map)
- [Newer MACs](#newer-macs)
- [Repository, testbenches and CI](#repository-testbenches-and-ci)

## Features

- **One kernel per QSFP port**, `ethernet_flow_0` and `ethernet_flow_1`, around the UltraScale+ CMAC with RS(528,514) FEC on four lanes of 25.78 Gb/s.
- **512 bit AXI-Stream in the kernel clock** in both directions, with an error mark per frame.
- **Flow control** in both directions, global pause or priority flow control on one priority, driven by the fill of the RX FIFO.
- **Receive address filter**, only the own address, broadcast and up to 64 joined groups enter, everything else is dropped at line rate.
- **Frame guards**, the RX FIFO drops or cuts frames that do not fit and the TX guard limits the frame length, both keep the streams framed and mark what they cut.
- **Monitoring** of the kernel streams, the MAC statistics, the line quality per lane and every link event.
- **Header only host API** with an interface version check, one call to configure a port and a reset to the build defaults.
- **Emulation** in sw_emu through an HLS pipe kernel and in hw_emu through the RTL with a DPI-C MAC stub, with a software switch between emulated ports.

## Quick start

### Make

```make
ETHERNET_FLOW_DIR := /path/to/EthernetFlow
ETHERNET_FLOW_BUILD_DIR := $(CURDIR)/build/ethernet-flow
include $(ETHERNET_FLOW_DIR)/ethernet_flow.mk

CXXFLAGS += -std=c++17 -I$(XILINX_XRT)/include $(ETHERNET_FLOW_INCLUDE)
LDFLAGS  += -L$(XILINX_XRT)/lib -lxrt_coreutil -luuid

my_host: my_host.cpp $(ETHERNET_FLOW_HEADER)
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
| `ETHERNET_FLOW_HEADER`, `ETHERNET_FLOW_FRAME_HEADER` | Paths of both headers as prerequisites of the host and kernel builds |

The targets `ethernet_flow_hw`, `ethernet_flow_hw_emu`, `ethernet_flow_sw_emu` and `ethernet_flow_switch` run the library Makefile with the [build parameters](#build-parameters).

### CMake

```cmake
set(ETHERNET_FLOW_DIR "/path/to/EthernetFlow")
list(APPEND CMAKE_MODULE_PATH "${ETHERNET_FLOW_DIR}/cmake")
find_package(EthernetFlow REQUIRED)

target_link_libraries(my_host PRIVATE EthernetFlow::host)
ethernet_flow_build_hw()
```

`find_package(EthernetFlow)` defines `EthernetFlow::host`, the variables of the Make table and the functions `ethernet_flow_build_hw()`, `ethernet_flow_build_hw_emu()`, `ethernet_flow_build_sw_emu()` and `ethernet_flow_build_switch()`.
The kernels build in `${CMAKE_BINARY_DIR}/ethernet-flow` unless `ETHERNET_FLOW_BUILD_DIR` says otherwise.
The consumer links XRT itself.
Kernels take the HLS helpers with `-I${ETHERNET_FLOW_INCLUDE_DIR}` in their `v++ --compile` command and depend on `ETHERNET_FLOW_FRAME_HEADER`.

### Link configuration

```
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
hw_emu needs only the `nk`, `slr` and `stream_connect` lines, sw_emu links `nk=ethernet_flow_sw_emu:2:ethernet_flow_sw_emu_0.ethernet_flow_sw_emu_1` with the same streams.

### Host

```cpp
#include <EthernetFlow.hpp>

ethernet_flow::EthernetFlow port(0, device, uuid);

ethernet_flow::Settings settings;
settings.address = 0x020000000001;
settings.groups = {0x030000000001};
port.configure(settings);
if (!port.wait_for_link(20000)) throw std::runtime_error("link down");

// run the kernels

ethernet_flow::Counters counters = port.counters();
for (const std::string &problem : counters.problems()) std::cerr << problem << std::endl;
```

## Stream interface

Both streams run in the kernel clock and carry one 64 byte beat per cycle.

| Signal | Width | Meaning |
| --- | --- | --- |
| `tdata` | 512 | Frame bytes, byte 0 in bits 7:0 |
| `tkeep` | 64 | Valid bytes of the last beat |
| `tlast` | 1 | Last beat of a frame |
| `tuser` | 1 | Error mark, valid at the last beat |
| `tvalid`, `tready` | 1 each | Handshake |

**Frames**
- A frame starts with the destination address and ends before the frame check sequence, the MAC adds it on transmit and removes it on receive.
- The application writes its own source address, the kernel does not insert it and counts frames whose source is not the own address.
- A switch learns the port of an address from the source of the frames it receives and sends frames for unknown addresses to every port, where the receive filters drop them.
- Until a port has sent, frames for it load the links of every port, so an application sends first, for example a broadcast.
- VLAN tags pass unchanged in both directions.
- Only the last beat of a frame carries a `tkeep`, it holds at least one byte from byte 0 on, every other beat leaves whole whatever its `tkeep` says.
- The kernel does not check the last beat, a gap in its `tkeep` sends junk bytes with a valid frame check sequence and an empty `tkeep` merges the frame into the next one.

**Lengths**
- A transmitted frame shorter than 60 bytes is padded with zero bytes, so received frames always hold at least 60 bytes and carry their own length if it matters.
- A transmitted frame longer than the limit of `set_max_frame`, 9216 bytes by default, ends at the limit with the error mark and its rest is dropped.
- The MAC receives frames up to 9596 bytes, the PC2 Ethernet switch forwards frames up to 9216 bytes.

**Error mark**
- On receive the mark flags a frame with a bad or stomped frame check sequence and a frame the RX FIFO had to cut, its data is not trustworthy.
- On transmit the mark makes the MAC send the frame with a bad frame check sequence, so the application can abort a frame it already started.

**Timing**
- The receive stream has no backpressure into the MAC, the RX FIFO absorbs the difference and requests pause frames before it fills.
- Line rate needs a kernel clock of at least 196 MHz, a slower clock falls behind and pauses the link partner.
- Send only after `wait_for_link` returned true.
- A core reset, a FEC change, the loopback and the own address restart the link and empty the FIFOs, so they belong to times without traffic.

**Placement**
- The MAC kernels sit in the SLR of the QSFP cages, SLR2 on the U280, so the stream endpoints belong there as well.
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
- A frame takes one beat more than its payload when the last payload beat holds more than 50 bytes.
- The payload of a received frame below 60 bytes ends with the padding of its transmitter, so short messages carry their own length.

```cpp
#include <EthernetFlowFrame.hpp>

// A frame built beat by beat carries its own fields behind the header.
ethernet_flow::stream_word first;
first.data = 0;
ethernet_flow::put_header(first.data, destination, own_address, 0x88B5);
ethernet_flow::put_lane(first.data, ethernet_flow::FIRST_FREE_LANE, sequence);

// A payload streamed from memory gets its header on the way out and loses it on the way in.
ethernet_flow::frame(payload, tx, destination, own_address, 0x88B5);
ethernet_flow::deframe(rx, received, destination, source, ethertype);
```

## Host API

One `EthernetFlow` object drives one port, its methods work the same in hw, hw_emu and sw_emu.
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

**Settings and resets**
- `configure` starts from `reset_configuration`, applies the FEC and the loopback with one core reset, sets the own address as pause source and opens the receive filter last.
- `reset_configuration` returns every setting to its build default, the registers keep their values between applications otherwise.
- An unset optional of `Settings` keeps the build default, `pause_priority` takes `PAUSE_GLOBAL` or a priority from 0 to 7.

**Addresses**
- An address is the 48 bit value with the first byte on the wire most significant.
- The own address also becomes the source of the pause frames, because switches drop frames with an all zero source.

**Counters**
- `Counters` is plain data, so applications can copy and gather it as bytes.
- `problems()` lists every nonzero counter that cost, damaged or misdirected a frame, `healthy()` is true while that list is empty.
- `frames_with_errors()`, `link_events()`, `bip_errors()` and `framing_errors()` sum the related counters.
- 64 bit counters are read with a stable high word, all counters run since the last counter reset.

**Backends**
- `XrtRegisters` drives a compute unit through `xrt::ip`, `SwEmuRegisters` runs the sw_emu pipe kernel and emulates the register map.
- Any other `Registers` implementation passes to `EthernetFlow(std::unique_ptr<Registers>, port)`, for example for a compute unit with another name or a platform without XRT.
- In sw_emu the counters read zero, the link is up while the pipes of the port exist and the CMAC attributes live in the object.

## Build parameters

The library Makefile takes the parameters as they are named here, `ethernet_flow.mk` and `FindEthernetFlow.cmake` take them with the prefix `ETHERNET_FLOW_`, for example `ETHERNET_FLOW_RX_FIFO_SIZE`.
The build stops on values that cannot work, such as a pause threshold above the room of the RX FIFO.

**Platform**, set these when you link for another card

| Parameter | Default | Meaning |
| --- | --- | --- |
| `BOARD` | `u280` | Board file under `boards/` with the part, the platform, the MAC sites, the transceivers and the clocks |
| `PLATFORM` | from the board | Platform of the `v++` link, it must match the application |

**Sizing**, set these when the defaults do not fit the traffic

| Parameter | Default | Meaning |
| --- | --- | --- |
| `RX_FIFO_SIZE` | `131072` | RX FIFO in bytes, a power of two, it holds what arrives after a pause request |
| `TX_FIFO_SIZE` | `32768` | TX FIFO in bytes, a power of two from 32768, which holds the largest transmit limit twice |
| `RX_FILTER_GROUPS` | `32` | Group entries of the receive filter, 1 to 64 |

**Reset defaults**, the host changes these at run time

| Parameter | Default | Meaning |
| --- | --- | --- |
| `FEC` | `rs528` | FEC at reset, `none` or `rs528` |
| `PAUSE_PRIORITY` | `3` | Pause class at reset, `global` or a priority from 0 to 7, the PC2 Ethernet switch runs priority 3 lossless |
| `MAX_FRAME` | `9216` | Transmit limit in bytes without the frame check sequence, 64 to 16383 |
| `RX_FILTER` | `1` | `1` drops every frame until the host accepts addresses, `0` passes every frame |
| `PAUSE_QUANTA` | `65535` | Pause time a sent pause frame asks for in units of 512 bit times |
| `PAUSE_REFRESH` | `32767` | Quanta after which a held pause request repeats its frame, below `PAUSE_QUANTA` |

**Expert**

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
- Through the PC2 Ethernet switch up to 592 beats arrived after a request at 9000 bytes, the default RX FIFO leaves 1024 beats above the request.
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
- The MAC counts packets, bytes, address classes and errors in both directions and pause frames per class with the last received pause time.
- BIP-8 and sync header errors per PCS lane measure bit errors without FEC even on an idle link, with FEC the corrected and uncorrected codewords and the symbol errors per lane do.
- A link event counts every change of a link status into its bad state, so a link that dropped during a run shows even when it came back.
- Every counter lives in the clock domain of its source and reaches the registers as a snapshot.

### Emulation

- Both emulation kernels exchange beats through named pipes laid out by [topomux](https://github.com/pc2/topomux), the tool that also configures the optical switch.
- The port of instance `i` on rank `r` writes `rank{r}/link_i{i}_tx` under `ETHERNET_FLOW_PIPE_DIR` and reads `rank{r}/link_i{i}_rx`.
- `tools/topomux <loopback|direct|switch|pair> N --links-per-fpga L --backend emulation --base-dir DIR | bash -e` creates a topology.
- A pipe record carries one beat, 64 data bytes, 8 keep bytes and 4 flag bytes with the last beat and the error mark, `include/ethernet_flow_pipe.h` defines it.
- The software switch learns source addresses, forwards learned unicast frames to their port and floods the others, lets frames wait in front of a slow port and passes marked frames with their mark.
- It models priority flow control on priority 3, `--pfc-priority` selects another priority and `--no-pfc` a switch without flow control.
- The hw_emu stub sends pause frames when the request of the kernel changes and after every refresh, a quanta lasts one beat.
- The sw_emu kernel pads, filters and limits frames like the kernel and discards received pause frames.
- `test/scripts/run_emu.sh` shows the loopback, direct, switch and pair topologies in both emulation targets.

## Register map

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

## Newer MACs

The Versal DCMAC of newer cards serves up to six ports from one hard block, with segmented streams, FEC modes for PAM4 lanes and statistics in user logic.
The interface already abstracts what would change.
- The stream interface with its error mark stays, a DCMAC kernel converts its segments like this kernel converts the clocks of the CMAC.
- `mac()` names the MAC, its line rate, stream width, FEC modes and lanes, `Fec` covers RS(544,514), and `set_fec` refuses modes the MAC lacks.
- `Counters` sizes its per lane counters by the lanes of the MAC, a new counter layout comes with a new interface version that the constructor checks.
- The CMAC attributes and the DRP registers stay CMAC only, `set_pause_source` hides them.
- A platform without XRT needs only another `Registers` backend.

## Repository, testbenches and CI

```
EthernetFlow/
├── rtl/
│   ├── ethernet_flow.v.template.v  kernel top, one copy per QSFP port
│   ├── core/                    MAC independent modules, register block, register slices, FIFOs, filter, guards, padding, pause gate, counters
│   ├── mac/cmac_usplus/         bring up and reset of the UltraScale+ CMAC
│   ├── mac/stub/                DPI-C pipe stub that replaces the CMAC in hw_emu
│   └── tb/                      Verilog testbenches
├── boards/u280/                 part, platform, MAC sites, GT quads, clocks and constraints of the Alveo U280
├── tcl/                         IP creation, kernel packaging and testbench scripts
├── hls/                         HLS kernel replacing the MAC in sw_emu
├── tools/                       software switch and the pinned topomux launcher
├── include/                     host API and pipe record format
├── cmake/, ethernet_flow.mk     CMake and Make integration
├── test/                        layer 2 microbenchmarks, see test/README.md
├── ci/                          CI command files and matrices
├── analysis/                    Quarto page of the collected results
└── images/                      block diagram, editable in draw.io
```

**Standalone build**

```bash
source env.sh
make ethernet_hw ethernet_hw_emu ethernet_sw_emu ethernet_switch BUILD_DIR=build
```

One CMAC IP and one kernel are built per QSFP port, because the MAC site and the transceivers differ per port.

**Testbenches** run in xsim, every target has a `_gui` variant.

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

**CI** uses the PC2 `hpc-ci-component`, every step is content addressed and a cached result skips its Slurm job.
- `check:host` builds the validation host, runs the C simulations of the kernels and the HLS helpers and the testbenches, compiles the switch and the sw_emu kernel and validates the scripts, matrices and the resource collector.
- `emu-build` and `emu-run` build and run the emulation images, `hw-build` synthesizes the validation image and `hw-run` runs the hardware matrix.
- Cases with `FIXED_LINKS=1` run on the node in `PC2_FIXED_LINKS_NODES` inside the reservation `PC2_FIXED_LINKS_RESERVATION`, one at a time.
- `eval` renders the evaluation page into `public`, which `pages` publishes.
- `SKIP_HW=true` or `[skip hw]` skips the hardware stages, `SKIP_HW_RUN=true` or `[skip hw-run]` skips only the runs and the evaluation.

**Evaluation** renders the collected results with Quarto and Julia.
- `analysis/index.qmd` loads the collected results through `analysis/results.jl` and includes the benchmark sections from `analysis/*.qmd`, plots come from `analysis/plots.jl`.
- The page covers link state, traffic patterns, frame and message latency, frame sizes, gaps between bursts, burst depth, flow control, the soak, resource usage, timing and clock domain crossings.
- `ci/collect-resources.py` reads the routed utilization of every compute unit from the system metadata of each collected xclbin with `xclbinutil` and `parse-vitis-report` into `kernel-resources.json`.
- The hardware link runs `test/tcl/report_cores.tcl` after routing, it reports every EthernetFlow core down to its submodules, the worst path per clock inside the core and through each interface, and the clock domain crossings.
- The collector adds these reports of every core to `kernel-resources.json`, the findings of Warning and Critical crossings stay in the extracted reports of the hardware build.
- `ci/render-analysis.sh` collects the resources, runs `analysis/test_results.jl` and renders the page, `ETHERNET_FLOW_RESULTS_FILE` selects a collected `hpc-ci-results.json`, `ETHERNET_FLOW_JULIA_DEPOT` the Julia depot and `ETHERNET_FLOW_UV_CACHE` the uv cache of the report parser.
