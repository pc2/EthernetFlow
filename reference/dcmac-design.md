# DCMAC design

## IP versions

The integration supports DCMAC 2.5 with Vivado 2024.2 and DCMAC 3.0 with Vivado 2025.1.
Both use the same coupled 200G framing, FEC configuration and native register workbook.

The transmitter requires immediate `tready` backpressure and a zero `AXIS_TAF_BP_THRESH` value at native register 0x034.
For DCMAC 3.0, `USE_AXIS_ALMOSTFULL_INDICATION` is zero and `ENABLE_ALL_PORTS` is zero.

The host checks the native threshold before stopping or resetting a port.
Shared core initialization can set this threshold to zero only when every mapped transmitter on the core is disabled and has stopped at a frame boundary.
It verifies the register readback and leaves port configuration and resets unchanged.

## Stream conversion

### Native layout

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

### Legal segment patterns

The transmit and receive segmented AXI sections of PG369 versions 2.5 and 3.0 define the legal framing patterns.
A fresh frame starts in segment zero, another start within a cycle immediately follows an end.
Frames occupy at least four segments, so a cycle contains at most one start and one end.
Enabled segments have no gaps, unused trailing segments follow a frame end.
RX may insert invalid cycles inside a frame and provides no backpressure.

### Receive assembler

The RX assembler accepts every native cycle through a 64 byte input register and stores sixteen segments in four register banks.
It emits up to eight segments per cycle and stops at the first frame end.
At most eleven segments remain after consumption, so four incoming segments fit without depending on the current output decision.

Each bank accepts at most one write and supplies at most two reads per cycle, separate read and write pointers avoid moving retained data.
Registered bank reads and output assembly each take one MAC cycle and accept a new selection every cycle.
Framing metadata advances with the payload through the 128 byte bank read registers and 128 byte output register.

The shared FIFO admission stage holds another 128 byte beat and reserves room for its pending write.
The [finite state check](../tests/rtl/tcl/check_dcmac_rx_patterns.tcl) verifies the receive backlog bound under the guide constraints.

### Transmit serializer

The TX serializer holds two 128 byte beats and a 64 byte output register.
It emits the lower and upper halves of each beat, omitting the upper half of a final beat containing at most 64 bytes.
Each frame starts in segment zero, trailing segments remain disabled.
The packet FIFO supplies every started frame without gaps, prefetching maintains continuous transmission within a frame.

Every offered transfer remains stable until the immediate DCMAC ready handshake accepts it.
A pause prevents new frame scheduling and is acknowledged only after the active frame and offered transfer have drained.
The shared pause controller registers each port's stop and acknowledgement decisions, its polled output keeps the acknowledgement and port identifier aligned.

### Application interfaces

Application TX ingress and RX egress use register slices that register payload, framing, valid and ready with skid storage for stalls.

The common application monitor counts frames, wait cycles, FIFO occupancy and application errors for both MACs.
The DCMAC native stream monitor registers accepted transfer metadata before byte arithmetic, frame and byte increments advance together.
Reset and counter clear discard pending increments.

## Buffering and throughput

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

## Runtime configuration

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

## Initialization and resets

Native register accesses must be serialized across ports sharing a DCMAC, shared core resets affect all its ports.
Port configuration requires stopped application and peer traffic and flushes the selected EthernetFlow FIFOs.

Both native channels of a 200G port remain flushed and held in TX and RX SerDes reset during configuration.
TX SerDes reset releases first, TX_INIT must assert within one second before channel flush releases, RX SerDes reset releases last.
This sequence follows the Reset Port Description and Startup Procedures sections of PG369 versions 2.5 and 3.0.

Initialization programs native pause classification, source addresses, timers and acknowledgement processing.
The host verifies native FEC, every pause quanta field and both pause source addresses against the requested settings.

The platform supplies startup clocks and resets, optional GT receive reset control supports link recovery.
A native receive core reset affects every port sharing that core, it requires stopped traffic on all affected ports.

The [TaPaSCo guide](../integrations/tapasco/README.md) describes platform wiring and discovery, the [Rust host guide](../host/rust/tapasco/README.md) describes configuration and recovery commands.

