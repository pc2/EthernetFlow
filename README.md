# EthernetFlow

Ready to link 100G Ethernet kernel for Xilinx Alveo cards, with pause based flow control, monitoring and full software/hardware emulation support.
Usable as a library in any Vitis project via Make or CMake, validated by the layer 2 microbenchmarks in [`test/`](./test).

The [CI evaluation](analysis/) renders the measured frame loss, throughput, latency and link state of every validation run into a book.

## What you get

- A packaged RTL kernel (`ethernet_flow_hw_0.xo`, `ethernet_flow_hw_1.xo`) per QSFP port around the UltraScale+ Integrated 100G Ethernet Subsystem with RS-FEC, running on four lanes at 25.78 Gb/s each.
- Two 512 bit AXI-Stream interfaces at the kernel clock, the kernel pads short frames, buffers whole frames in front of the MAC and crosses into the MAC clocks.
- Flow control in both directions, global pause or priority flow control on one priority, a received pause frame stops the transmitter between frames, and the RX FIFO thresholds request pause frames from the link partner.
- A receive address filter in front of the RX FIFO, only the own address, broadcast and the joined groups, 32 by default, enter, everything else is dropped at line rate and counted.
- A frame guard at the RX FIFO, a frame that does not fit is dropped as a whole and counted, so the stream stays framed.
- A monitoring module with the MAC statistics (packets, bytes, address classes, FCS, code and length errors, pause frames per class, transmit underflows), the line quality (BIP-8 and sync header errors per PCS lane, RS-FEC codewords and symbol errors), link events and the kernel counters (frames, stalled cycles, FIFO fill, dropped and cut frames, pause requests, paused cycles).
- A header only host API (`include/EthernetFlow.hpp`) that wraps the AXI-Lite control register interface.
- Full emulation support through two replacement kernels and a software switch:
  - `ethernet_flow_sw_emu.xo`: HLS kernel that tunnels the streams through named pipes (fast, for HLS/host-code verification)
  - `ethernet_flow_hw_emu_{0,1}.xo`: same RTL as hw, but the MAC is replaced by a DPI-C pipe stub (cycle-accurate FIFO, pause and padding behavior, runs in xsim)
  - `ethernet_switch`: learns addresses and forwards between any number of emulated ports like the real switch, direct and loopback connections need no switch
- Build integration fragments for both Make (`ethernet_flow.mk`) and CMake (`cmake/FindEthernetFlow.cmake`).

Tested on the Alveo U280 with XRT 2.16.

## Repository layout

```
EthernetFlow/
├── rtl/
│   ├── ethernet_flow.v.template.v  kernel top, one copy per QSFP port
│   ├── core/                    MAC independent modules, register block, FIFOs, address filter, padding, pause gate, counters
│   ├── mac/cmac_usplus/         bring up and reset of the UltraScale+ CMAC
│   ├── mac/stub/                DPI-C pipe stub that replaces the CMAC in hw_emu
│   └── tb/                      Verilog testbenches, register block, padding, pause, filter, link, DRP bridge, hw_emu loopback
├── boards/
│   └── u280/                    part, platform, MAC sites, GT quads, clocks and constraints of the Alveo U280
├── tcl/                         IP creation, kernel packaging and testbench scripts
├── hls/                         HLS kernel replacing the MAC in sw_emu
├── tools/
│   ├── ethernet_switch/         software switch between emulated ports
│   └── topomux                  pinned launcher of the topology tool
├── include/
│   ├── EthernetFlow.hpp         header only host API
│   └── ethernet_flow_pipe.h     pipe transport shared by the stubs and the switch
├── cmake/
│   └── FindEthernetFlow.cmake   CMake integration (find_package)
├── Makefile                     library build, produces the .xo kernels
├── ethernet_flow.mk             Make fragment to include from your Makefile
├── env.sh                       Noctua 2 software modules
├── test/                        layer 2 microbenchmarks, the validation application (see test/README.md)
├── ci/                          CI command files and matrices
└── analysis/                    Quarto book of the collected results
```

## Building the library standalone

```bash
source env.sh
make ethernet_hw      # builds build/ethernet_flow_hw_0.xo, build/ethernet_flow_hw_1.xo
make ethernet_hw_emu  # builds build/ethernet_flow_hw_emu_0.xo, build/ethernet_flow_hw_emu_1.xo
make ethernet_sw_emu  # builds build/ethernet_flow_sw_emu.xo
make ethernet_switch  # builds build/ethernet_switch
make all              # everything
```

The design creates one CMAC IP and one kernel per QSFP port, because the MAC site and the GT quad differ per port.
All artifacts are written under `$(BUILD_DIR)`, which defaults to `./build`.
You can override it with `make BUILD_DIR=/somewhere/else ethernet_hw` to keep builds out of the source tree.

### Configuration parameters

```bash
make ethernet_hw PADDING_MODE=2           # pad short frames to 64 bytes
make ethernet_hw RS_FEC=0                 # start without RS-FEC
make ethernet_hw RX_FIFO_SIZE=131072      # larger receive buffer
```

All parameters are also forwarded automatically when the library is built through `ethernet_flow.mk` or `FindEthernetFlow.cmake`.

| Variable             | Default | Meaning |
| -------------------- | ------- | ------- |
| `BOARD`              | `u280`  | Board file under `boards/` with the part, the platform, the MAC sites, the GT quads and the clocks |
| `PADDING_MODE`       | `1`     | Short frames, `0` unchanged, `1` padded to 60 bytes, `2` padded to 64 bytes |
| `RS_FEC`             | `1`     | RS-FEC at reset, the host can switch it at runtime |
| `PAUSE_QUANTA`       | `65535` | Pause time a sent pause frame asks for, in units of 512 bit times |
| `PAUSE_REFRESH`      | `32767` | Quanta after which a pause frame is repeated while the request holds |
| `PAUSE_PRIORITY`     | `global` | Pause class at reset, `global` for 802.3x pause or a priority from 0 to 7 for priority flow control |
| `RX_FILTER`          | `1`     | Receive address filter at reset, `1` drops every frame until the host accepts addresses, `0` passes every frame |
| `RX_FILTER_GROUPS`   | `32`    | Group entries of the receive filter, 1 to 64 |
| `RX_FIFO_SIZE`       | `65536` | RX FIFO size in bytes, 64 bytes per beat |
| `RX_FIFO_PROG_FULL`  | depth / 2 | RX FIFO fill in beats that requests a pause |
| `RX_FIFO_PROG_EMPTY` | depth / 8 | RX FIFO fill in beats that releases the pause |
| `TX_FIFO_SIZE`       | `32768` | TX FIFO size in bytes, it must hold a whole maximum frame |
| `PART`               | `xcu280-fsvh2892-2L-e` | Target device part |
| `PLATFORM`           | `xilinx_u280_gen3x16_xdma_1_202211_1` | Target platform |
| `INIT_CLK`           | `100`   | Free running clock of the platform in MHz |
| `GT_REF_CLK`         | `156.25` | Reference clock of the QSFP cages in MHz |
| `CMAC_CORE_<n>`, `GT_GROUP_<n>` | U280 values | MAC site and GT quad of QSFP port `n` |
| `CMAC_VERSION`       | `3.1`   | CMAC IP core version |

### Flow control

The kernel enables both pause directions of the MAC.
The pause class is either global pause or priority flow control (IEEE 802.1Qbb) on one priority, `PAUSE_PRIORITY` selects it at reset and `set_pause_priority` at runtime.
A received pause frame raises the pause request of the MAC for the requested time, the kernel closes the gate between the TX FIFO and the MAC at the next frame boundary and reopens it when the request expires.
In global mode every received class stops the transmitter, with a priority only that priority and global pause stop it.
The RX FIFO raises a pause request of the class when its fill reaches `RX_FIFO_PROG_FULL` beats and releases it below `RX_FIFO_PROG_EMPTY` beats, the MAC sends the pause frames, repeats them every `PAUSE_REFRESH` quanta and sends a zero quanta frame on release.
A request holds for at least 16 MAC cycles as the MAC requires, and a new class takes effect between two requests.
The counters record global and priority pause frames separately in both directions, the number of requests, the beats that arrived while the FIFO was above the request threshold, and the cycles the transmitter was paused.
Both directions can be switched off at runtime through the control register.

The pause frames carry the own address of the port as source address, `set_address` writes it into the MAC through its dynamic reconfiguration port.
Until then they carry `02:00:00:00:0p:fe` for port p, because switches drop frames with an all zero source address, the default of the MAC.
A switch never forwards pause frames, a port with flow control acts on them and pauses its own senders when its buffer fills, a port without discards them.
A port with priority flow control ignores global pause, so the kernel needs the lossless priority of the switch.
The switch assigns untagged frames the priority of their port, so that port priority must be the lossless priority.
With flow control a receiver that stops reading blocks its senders instead of losing frames, and through such a switch the pause stops all traffic of the sender on that priority.

### Receive address filter

The filter sits in front of the RX FIFO in the MAC receive clock domain and decides at the first beat of a frame.
A frame enters when its destination is the own unicast address, broadcast while accepted, any group address while all groups are accepted, or one of the `RX_FILTER_GROUPS` joined groups.
Every other frame is dropped as a whole at line rate and counted as filtered, so traffic for other ports never occupies the FIFO and never causes a pause request.
With `RX_FILTER=1` the filter starts enabled without any accepted address, nothing enters until the host sets the own address, joins groups or accepts broadcast.
A switch floods unicast frames for addresses it has not learned yet, group addresses without a membership entry and the traffic of other jobs while VLAN isolation is missing, the filter keeps all of it out.
The settings cross into the MAC clock as consistent snapshots, a change applies from the next frame on.

### Receive frame guard

The MAC receiver has no ready signal.
The RX FIFO accepts a frame only when a maximum frame of 9600 bytes fits at its first beat, otherwise the whole frame is dropped and counted.
A frame that loses a beat after others entered the FIFO is closed with a last beat of one zero byte and counted as cut, so the receiver never sees two frames merged.

### Monitoring

The counters live in the clock domain of their source and reach the register block as snapshots, every counter runs from the last counter reset.
The kernel counts the frames and the stalled cycles of its streams and the largest fill of both FIFOs, the MAC counts packets, bytes and errors in both directions.
The frames the TX FIFO hands to the MAC and the transmit underflows of the MAC show where a frame got lost on its way out.
BIP-8 and sync header errors per PCS lane measure the bit errors of a link without RS-FEC even while it is idle, with RS-FEC the corrected and uncorrected codewords and the symbol errors per lane do.
A link event counts every change of a link status into its bad state, such as lost alignment, high bit error rate or a fault, so a link that dropped during a run shows even when it came back.
Received pause frames count per class, with a pause time and with zero time that releases the pause, and keep the last time of every class.
Frames, bytes, cycles and codewords take 64 bit, errors and events 32 bit.

### Emulation

Both emulation kernels replace the MAC by an emulated port that exchanges stream beats through named pipes laid out by [topomux](https://github.com/pc2/topomux), the same tool that configures the optical switch for the hardware.
The port of instance `i` on MPI rank `r` owns the FIFO `rank{r}/link_i{i}_tx` under `ETHERNET_FLOW_PIPE_DIR` and reads `rank{r}/link_i{i}_rx`, a link to the FIFO of its peer, so a topology is a set of links between these files and `tools/topomux <loopback|direct|switch|pair> N --links-per-fpga L --backend emulation --base-dir DIR | bash -e` creates it.
`switch` and `direct` connect the first L ports of every rank, `pair` connects port 0 with port 1 of every rank, a port whose pipes the topology does not create stays down.
A record carries one beat, 64 data bytes, 8 keep bytes and 4 last bytes, the format is defined in `include/ethernet_flow_pipe.h` for the stubs, the switch and your own tools.

The Ethernet switch is the device `eth` of topomux, the `switch` topology connects link 0 of every rank to its own port of the device, and `ethernet_switch DIR/eth` serves these ports.
The software switch learns the source address of every frame on the port it arrived on, delivers a learned unicast address to its port, floods unknown and group addresses to every other port, and lets a frame wait in front of a slow port instead of dropping it, so it behaves like the real switch without its buffer limit.

Pause frames travel through the pipes as MAC control frames of one record.
The hw_emu stub sends one when the request of the kernel changes and after every refresh, turns received ones into the pause request of the kernel, and counts a quanta as one cycle, the time of one beat.
Its transmit pipe holds one page, about 50 beats, so as little data is in flight after a pause as on a short cable.
The sw_emu kernel discards received pause frames and applies the receive address filter, its streams never lose a frame.
The software switch models ports with priority flow control on priority 3 that give every frame this priority, `--pfc-priority` selects another priority and `--no-pfc` a switch without flow control.
It ignores global pause, stops the output of a port while the port pauses the priority, and pauses a port whose frames occupy more than `--xoff-beats` in the queues until they fall below `--xon-beats`.
A pause lasts until its release, because emulated time does not follow the wall clock, and the output pipes of the switch hold one page as well.
The launcher `tools/topomux` pins a topomux revision and runs it through `uv`, `ETHERNET_FLOW_TOPOMUX_SPEC` selects another source such as a local checkout.

The hw_emu image links the DPI source, pass `ETHERNET_FLOW_DPI_SRC` to `v++` as `--vivado.prop "fileset.sim_1.{xsim.compile.xsc.more_options}={<path>}"`.
The host API starts the sw_emu kernel itself and ends it when the `EthernetFlow` object is destroyed, in hw_emu it talks to the kernel registers as on hardware.
`test/scripts/run_emu.sh` shows the complete flow for the validation, loopback, direct, switch and pair topologies in both emulation targets.

### Testbenches

```bash
make run_control_s_axi_tb  # AXI-Lite control protocol and register map
make run_padding_tb        # padding of short frames
make run_pause_tb          # pause request thresholds and the transmit gate
make run_filter_tb         # receive address filter
make run_link_tb           # link bring up sequence
make run_drp_tb            # DRP bridge against the simulation model of the CMAC
make run_hw_emu_tb         # hw_emu kernel top through the pipe stub in loopback
```

Interactive variants with `_gui` suffix are also available.

## Using the library from a Make project

Add two lines to your Makefile:

```make
ETHERNET_FLOW_DIR := /path/to/EthernetFlow
include $(ETHERNET_FLOW_DIR)/ethernet_flow.mk
```

You now have these variables available:

| Variable                   | Use |
| -------------------------- | --- |
| `ETHERNET_FLOW_XOS_HW`     | `.xo` paths for hw kernels (both ports). Pass the ones you link to `v++ --link`. |
| `ETHERNET_FLOW_XOS_HW_EMU` | `.xo` paths for hw_emu kernels |
| `ETHERNET_FLOW_XO_SW_EMU`  | `.xo` path for the sw_emu kernel |
| `ETHERNET_FLOW_SWITCH`     | Path of the software switch binary |
| `ETHERNET_FLOW_TOPOMUX`    | Pinned topomux launcher that lays out emulated and hardware links |
| `ETHERNET_FLOW_DPI_SRC`    | Path to `ethernet_flow_dpi.c`. Required for hw_emu xclbin linking via `--vivado.prop`. |
| `ETHERNET_FLOW_INCLUDE`    | `-I` flag pointing at `EthernetFlow.hpp`. Add to your host `CXXFLAGS`. |
| `ETHERNET_FLOW_HEADER`     | Full path to `EthernetFlow.hpp`. List as a prerequisite of your host build rule. |

And these phony targets: `ethernet_flow_hw`, `ethernet_flow_hw_emu`, `ethernet_flow_sw_emu`, `ethernet_flow_switch`.
Each delegates to the library Makefile and forwards configuration overrides (`PADDING_MODE`, `RS_FEC`, `PLATFORM`, `PART`, ...) automatically.

The link configuration connects the kernel streams and the QSFP pins of the port, on the U280 port 0 uses reference clock a of cage 0 and port 1 the same names with `qsfp1`:

```
[connectivity]
nk=ethernet_flow_0:1:ethernet_flow_0
stream_connect=my_sender.tx:ethernet_flow_0.tx_axis
stream_connect=ethernet_flow_0.rx_axis:my_receiver.rx
connect=io_clk_qsfp0_refclka_00:ethernet_flow_0/gt_refclk_0
connect=ethernet_flow_0/gt_port:io_gt_qsfp0_00
connect=ethernet_flow_0/init_clk:ii_level0_wire/ulp_m_aclk_freerun_ref_00
```

Minimal application Makefile:

```make
ETHERNET_FLOW_DIR := /path/to/EthernetFlow
include $(ETHERNET_FLOW_DIR)/ethernet_flow.mk

CXXFLAGS += -std=c++17 -I$(XILINX_XRT)/include $(ETHERNET_FLOW_INCLUDE)
LDFLAGS  += -L$(XILINX_XRT)/lib -lxrt_coreutil -luuid

my_host: my_host.cpp $(ETHERNET_FLOW_HEADER)
	$(CXX) -o $@ $< $(CXXFLAGS) $(LDFLAGS)

my_design.xclbin: $(ETHERNET_FLOW_XOS_HW) my_kernel.xo link.cfg
	v++ --link --target hw --platform $(PLATFORM) --config link.cfg --output $@ \
	    $(firstword $(ETHERNET_FLOW_XOS_HW)) my_kernel.xo
```

## Using the library from a CMake project

```cmake
set(ETHERNET_FLOW_DIR "/path/to/EthernetFlow")
list(APPEND CMAKE_MODULE_PATH "${ETHERNET_FLOW_DIR}/cmake")
find_package(EthernetFlow REQUIRED)

target_link_libraries(my_host PRIVATE EthernetFlow::host)
ethernet_flow_build_hw()
```

`find_package(EthernetFlow)` defines `EthernetFlow::host`, `ETHERNET_FLOW_XOS_HW`, `ETHERNET_FLOW_XOS_HW_EMU`, `ETHERNET_FLOW_XO_SW_EMU`, `ETHERNET_FLOW_SWITCH`, `ETHERNET_FLOW_TOPOMUX`, `ETHERNET_FLOW_DPI_SRC` and the functions `ethernet_flow_build_hw()`, `ethernet_flow_build_hw_emu()`, `ethernet_flow_build_sw_emu()` and `ethernet_flow_build_switch()`, which add the custom targets `ethernet_flow_hw_kernels`, `ethernet_flow_hw_emu_kernels`, `ethernet_flow_sw_emu_kernel` and `ethernet_flow_switch`.
Set `ETHERNET_FLOW_BOARD`, `ETHERNET_FLOW_PLATFORM`, `ETHERNET_FLOW_PADDING_MODE`, `ETHERNET_FLOW_RS_FEC` or `ETHERNET_FLOW_BUILD_DIR` before `find_package`, every build parameter is forwarded with the `ETHERNET_FLOW_` prefix.
The consumer links XRT itself.

## Host API

```cpp
#include <EthernetFlow.hpp>

ethernet_flow::EthernetFlow mac(0, device, uuid);
// The address also becomes the pause source, which restarts the link, so it comes first.
mac.set_address(0x020000000001);
if (!mac.wait_for_link(20000)) throw std::runtime_error("link down");
// Nothing enters before the host accepts addresses.
mac.join_group(0x030000000001);
mac.reset_counters();
// run kernels
ethernet_flow::Counters counters = mac.counters();
if (counters.frames_with_errors() > 0) {
    // damaged frames reached the receive stream
}
if (counters.rx_dropped_frames > 0) {
    // the receive FIFO was full and dropped frames
}
if (counters.link_events() > 0) {
    // the link lost alignment or reported a fault since the counter reset
}
```

A link counts as up once two reads half a second apart show it aligned and transmitting without local or remote fault.
In sw_emu the object runs the pipe kernel, the link is up while the pipes of the port exist, the counters read as zero and the controls are kept in the object, in hw_emu everything works as on hardware with a link that never sees a bit error.
The counters run since the last counter reset, 64 bit counters are read with a stable high word.
Frames with a bad FCS, fragments, frames cut at the maximum length of the MAC and frames cut at the RX FIFO reach the receive stream without a mark, so received data is intact only while `frames_with_errors()` stays zero.
`set_rs_fec` changes RS-FEC with a core reset, so the link comes up again afterwards, `set_rx_pause` and `set_tx_pause` switch the two flow control directions, `set_pause_priority` selects global pause with `PAUSE_GLOBAL` or priority flow control on a priority, and `set_pause_timing` the quanta of sent pause frames.
A nonzero own address from `set_address` also becomes the source of the pause frames, the MAC takes it in its DRP reset, so the link comes up again afterwards.
`pause_source` and `set_pause_source` read and set that source alone, `read_mac_attribute` and `write_mac_attribute` reach any attribute of the DRP map in PG203, whose rows for `CTL_TX_DA_PPP` are wrong, the simulation model puts it at 0x18 to 0x1a.
`set_address`, `set_broadcast`, `join_group` and `leave_group` choose what the receive filter accepts, `set_all_groups` accepts every group address and `set_filter` turns the filter off or on, an address is the 48 bit value with the first byte on the wire most significant.

### Register map

| Address | Register        | Content |
| ------- | --------------- | ------- |
| `0x010` | core reset      | Bit 0 holds the MAC, the FIFOs and the link logic in reset |
| `0x014` | counter reset   | Bit 0 clears every counter |
| `0x018` | configuration   | Padding mode, FIFO depths, RS-FEC default, emulation flag, pause class default |
| `0x01c` | fifo thresholds | RX FIFO request and release thresholds in beats |
| `0x020` | link status     | Receiver state, faults, reset done, GT power good, enables, pause state, RS-FEC state |
| `0x024` | control         | RS-FEC, loopback, honor received pause, request pause, priority, priority flow control |
| `0x028` | pause timing    | Pause quanta and refresh |
| `0x02c` | fifo status     | FIFO threshold flags |
| `0x030` | drp command     | Bits 9:0 attribute address of the MAC, bit 16 write, a write starts the access |
| `0x034` | drp write data  | Bits 15:0 data of the next write |
| `0x038` | drp status      | Bits 15:0 data of the last read, bit 31 busy |
| `0x03c` | drp reset       | Bit 0 holds the MAC in its DRP reset while attributes change |
| `0x100` | filter          | Enable, accept broadcast, accept every group |
| `0x104` | own address     | Low word with the last four bytes, high word with the first two bytes |
| `0x110` | group table     | Two words per entry like the own address, bit 31 of the high word marks the entry valid |
| `0x400` | counters        | 182 words, see `CounterWord` in the host header |

## Validation

[`test/`](./test) holds the layer 2 microbenchmarks.
Two HLS kernels per port drive and drain the kernels of both ports with pattern frames, the host measures loss, reordering, corruption and throughput for unicast, bidirectional, multicast and incast traffic on one port or on both at the same time.
The test is also the reference for using the library from CMake and for running the emulation topologies.

## CI

The pipeline uses the PC2 `hpc-ci-component`, every step is content addressed and a cached result skips its Slurm job.
`check:host` builds the validation host, runs the kernel C simulation, compiles the switch and the sw_emu kernel, dry runs the library Makefile, runs the seven testbenches in xsim and validates the scripts and matrices on the shell runner.
`emu-build` builds the sw_emu and hw_emu images, `emu-run` runs loopback, direct, switch and pair topologies on them, the small hw_emu cases in the simulator.
`hw-build` packages the kernels and synthesizes the validation image, `hw-run` executes the hardware matrix with Slurm parameters from `ci/slurm-hw-run.sh`.
Cases with `FIXED_LINKS=1` run on the node in `PC2_FIXED_LINKS_NODES`, whose ports are cabled to the Ethernet switch, the others on FPGA nodes outside `PC2_VITIS_EXCLUDE_NODES`.
The fixed links jobs run in the Slurm reservation `PC2_FIXED_LINKS_RESERVATION` of their node, which the fpga partition allocates whole, so they run one at a time.
`eval` collects the CSV extracts and renders the evaluation book into `public`, which `pages` publishes.
Hardware stages skip on `SKIP_HW=true` or a `[skip hw]` commit message.
`SKIP_HW_RUN=true` or a `[skip hw-run]` commit message skips only the hardware runs and the evaluation, the image still builds.

## Evaluation

Quarto renders the collected results into a book with its Julia engine.
The chapters are Markdown in `analysis/*.qmd`, their Julia cells load the CSV extracts through `analysis/results.jl` and plot them with CairoMakie through `analysis/plots.jl`.
One chapter answers one question, link state, the throughput of the traffic patterns, the latency of single frames, frame sizes, traffic patterns per rank count, incast with burst depth, and the soak, the overview lists every indexed combination and links the data as CSV.
`ci/render-analysis.sh` loads the Quarto and Julia modules, instantiates the pinned environment in `analysis`, runs `analysis/test_results.jl` and writes the book to `analysis/_book`.
Run it locally with a collected `hpc-ci-results.json`, `ETHERNET_FLOW_RESULTS_FILE` selects the snapshot and `ETHERNET_FLOW_JULIA_DEPOT` the Julia depot, a colon separated list reads packages from further depots.

## License

EthernetFlow is available under the MIT license, see `LICENSE`.
