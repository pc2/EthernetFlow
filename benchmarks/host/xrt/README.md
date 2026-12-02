# XRT benchmark host

The validation measures the raw Ethernet path of an Alveo U280, the EthernetFlow kernels on both QSFP ports behind the PC2 Ethernet switch.
It answers how many frames arrive, where they get lost and how fast the link runs, without any transport protocol on top.
The results validate the library and feed the switched Ethernet path of the streaming collectives router.

All commands run from the repository root.

## Measurement

Two HLS kernels sit next to the EthernetFlow kernel, `eth_send` drives its transmit stream and `eth_recv` drains its receive stream.

`ETHERNET_FLOW_TEST_DATA_WIDTH` selects 512 or 1024 bits at compile time and defaults to 512.
The stream type, keep masks, capture beat size and counter expectations follow this width.
The payload pattern uses fixed 64 byte blocks, so both widths produce identical Ethernet frames.
The XRT build uses 512 bits, the [TaPaSCo V80 benchmark build](../../device/tapasco/README.md) uses 1024 bits.

The sender writes complete Ethernet frames with a 14 byte header, a 16 byte benchmark header at byte 16 and a deterministic payload pattern from byte 32.
The benchmark header carries a magic word, a sequence number per sender, the frame size and a source ID.
Multicast identifies sources by sender port, other modes use the sender rank.

Every payload lane is a function of the sequence number, the beat index and the lane, so no memory is read while sending and every received byte is checked in the kernel.

The receiver accepts frames for its own MAC, up to two configured group MACs and broadcast with the benchmark ethertype and counts everything else as foreign.
Before every case the receiver drains frames that arrived after the previous kernel exited and reports them as stale frames.
It keeps one expected sequence number per source, so losses, reorderings and the first lost sequence are counted per sender in incast and multicast traffic.

It also counts header, payload and length errors, frames with the error mark of EthernetFlow, bytes and beats, cycles from the first to the last beat and total cycles, and copies the first beats into a capture buffer.
It ends when the expected frame count arrived or when the stream stayed idle for the configured time, so a lost frame never hangs a run.

The sender counts frames, beats, stalled cycles while the kernel withholds ready and its active cycles.
`--gap-frames N` lets the senders of the measured cases pause for `--gap-cycles` kernel cycles after every N frames, so the TX FIFO runs empty and the next frame starts into an empty FIFO.

In the latency mode the sender sends one frame at a time and waits until the receive kernel on the same card acknowledges it over an on chip stream, from the same port for a looped port and from the other port with `--cross-ports`.

`--messages` lists message payloads instead, every frame carries the 32 bytes of the Ethernet and benchmark headers in front of its share of the payload, so a message takes as many frames of every frame size as it needs and the last frame carries the rest.
The receiver then acknowledges only the last frame of every message and `--packets` counts messages.

The sender counts the kernel cycles from the first beat of every frame or message to its acknowledgement and reports the acknowledgements with the minimum, mean and maximum latency, a missing acknowledgement ends the sender after the idle timeout.
Both kernels write their counters to a small status buffer that the host reads after each case.

The host samples all counters of the kernel around every case, among them good and bad packets and bytes, FCS, code and length errors, transmit underflows, BIP-8 errors per PCS lane, link events, pause frames per class, frames dropped and cut at the receive FIFO and the pause requests the kernel raised, plus the link state bits.
Rank zero gathers all records and writes one CSV row per rank and case, the throughput columns come from the receiver cycle counters and the kernel clock recorded in the xclbin.

## Traffic Patterns

| Mode | Senders | Receivers |
| --- | --- | --- |
| `unicast` | Rank zero sends to rank one. | Rank one. |
| `bidir` | Every rank sends to the next rank. | Every rank. |
| `multicast` | Rank zero sends one multicast stream per active port. | Every port on the other ranks accepts all sender streams, `--multicast-per-port` restricts reception to the matching stream. |
| `incast` | Every other rank sends to rank zero. | Rank zero expects the sum of all senders. |
| `latency` | Every rank sends one frame or message at a time to its own card, from port p to port 1 - p with `--cross-ports`, otherwise back to the looped port. | The same rank, which acknowledges every frame or the last frame of every message to its sender. |

A run takes lists of frame sizes and frame counts and measures their cross product, each case repeats its burst for the given iterations.

A link counts as up once it stays aligned without local or remote fault for half a second.
Before the measurement every rank broadcasts a few frames so the switch learns all MAC addresses, then sends a few frames to the next rank, and a frame that arrives at a third rank shows that the switch still floods the address.
A switch port starts forwarding a few seconds after link up and learning lags behind forwarding, so the rounds repeat until both checks pass on every rank or `--warmup-timeout-ms` expires, and the host prints the rounds and seconds it took.
With one rank the sender feeds its own receiver.

## Receive Filter

Every port sets its own address and accepts broadcast for the warmup, multicast receivers accept all configured sender groups, `--rx-filter off` passes every frame instead.
The own address is also the source of the pause frames, the host sets it before waiting for the link, because the MAC takes it in a reset.

With `--group-members N` each port on ranks one to N accepts only its matching sender group, the other receivers expect nothing and fail if any test frame passes their filter.
A flooded unicast frame of the warmup counts as filtered on a third rank, so the warmup repeats until no rank filtered or received a foreign frame.

## Two Ports

`--ports 0,1` drives both QSFP ports at the same time, every port with its own sender, receiver and MAC.
Port p of rank r has the address `02:00:00:00:0p:rr` and the test group `03:00:00:00:0p:01`.

Multicast through the switch accepts both sender streams on every receiving port, their combined expected frame count and separate source IDs check delivery and ordering independently.
`--multicast-per-port` accepts and expects only the matching stream when the switch puts each port number in a separate VLAN.
Other modes and multicast with `--group-members` keep traffic on matching ports, `--cross-ports` sends from port p to port 1 - p of the destination instead.

The ports warm up one after another, the measured cases run on both ports together, and the CSV files carry a `port` column.

`run_emu.sh` takes the number of ports the topology connects from `LINKS_PER_FPGA`, the `pair` topology connects port 0 with port 1 of every rank, so one rank with `--ports 0,1 --cross-ports` tests both ports of a single card.

## Flow Control

`--pause` sets flow control on every rank before the warmup, `off`, `global`, or a priority from 0 to 7 for priority flow control, unset keeps the image default.
`--rx-interval N` lets the receiver read at most one beat in N cycles, so with four it falls well below the line rate at every frame size and congests its link.
`--rx-delay-ms N` starts the receivers of the measured cases N milliseconds after the senders, so flow control must hold every frame until the receivers read.

`--expect-pause` fails a row of the measured cases unless the path congested, `receivers` must have sent pause frames, `senders` must have received pause frames and been paused, `both` asks for both.
The warmup and the drain runs read at full speed without expectations.

`--pma-loopback` loops every port back inside its transceiver, so one rank sends to itself and flow control runs without the link partner.
The CSV records the pause setting and the read interval of every row.

The PC2 Ethernet switch is a Huawei CloudEngine 9860, its FPGA ports run priority flow control on priority 3 with port priority 3, so the untagged test frames land in the lossless queue.
The switch holds 100 KB of headroom on priority 3 per port, its default headroom lost 64 byte frames at line rate.
`PFC_PRIORITY` selects another priority for the hardware cases.

## Switch VLANs

The fixed CI cabling connects three cards to six switch interfaces.
All port 0 links belong to one VLAN and all port 1 links belong to another VLAN.
The benchmark sends untagged frames, access interfaces assign the VLAN on ingress and remove the tag on egress, as described in the [Huawei VLAN guide](https://info.support.huawei.com/info-finder/encyclopedia/en/VLAN.html).
Keep the existing FEC, priority 3 classification, PFC and headroom settings on all six interfaces.

These Huawei CLI commands use example VLANs 100 and 101 and example interfaces for one card.
Replace the interface names with the actual cabling and repeat each interface configuration for the matching port on every card.
The [Huawei command reference](https://e.huawei.com/~/media/EBG/Download_Files/loc/service/Huawei%20Cisco%20Xref%20Switch%20CLI.pdf) describes the access VLAN commands.

```text
system-view
vlan batch 100 101
interface 100GE1/0/1
port link-type access
port default vlan 100
quit
interface 100GE1/0/2
port link-type access
port default vlan 101
quit
commit
return
save
```

CloudEngine configurations that use candidate changes require `commit`, omit it on VRP versions that apply changes immediately.
Inspect each interface with `display this` before changing it, existing trunk or hybrid membership may need removal before changing the link type.
Verify the membership with `display port vlan`, `display vlan 100` and `display vlan 101`.
These VLANs need no VLANIF interfaces for the benchmark.

## Build

The host requires XRT, MPI and CMake.
Configure the host from the repository root.

```fish
cmake -S benchmarks/host/xrt -B work/host
```

Build the executable.

```fish
cmake --build work/host --target host
```

The [Vitis device guide](../../device/vitis/README.md) covers hardware and emulation image builds.
The host defaults to QSFP port zero, `--ports` selects other ports.

## Run

### Emulation

Emulation runs on the login node and checks the kernels and the host without hardware.
`run_emu.sh` lays out the emulated links with topomux through the pinned launcher `tools/topomux`, which needs `uv`, loopback connects every rank to itself, direct connects rank pairs without a switch, and switch starts the software switch of the library on the Ethernet switch device of the topology, then it runs one host per rank under `mpirun`.

Use an emulation build directory containing the image, host, `emconfig.json` and `ethernet_switch`.

```fish
env BUILD_DIR=work/emu bash benchmarks/host/xrt/scripts/run_emu.sh sw_emu direct 2 \
    --mode bidir \
    --sizes 64,1500 \
    --packets 1,100 \
    --idle-timeout-ms 200 \
    --strict
```

The CI command files `ci/emu-build.sh` and `ci/emu-run.sh` take `TARGET`, `TOPOLOGY`, `RUN_RANKS` and the case from the environment, the optional `PAUSE`, `RX_INTERVAL` and `EXPECT_PAUSE` select a flow control case, `GROUP_MEMBERS` a multicast case with non-members and `PORTS` and `CROSS_PORTS` a two port case, `ci/matrix/emu-run.txt` lists the combinations.

In hw_emu the idle timeout and the drain idle time count simulated cycles, so both stay at a millisecond, `--idle-timeout-ms 1 --drain-idle-ms 1`.
The host polls the kernel state instead of blocking in `xrt::run::wait`, which sleeps for its whole timeout in hw_emu.

### Hardware

Hardware runs need an FPGA allocation and use the same command files as CI.
One job runs the link check and then the cases listed in `TESTS` on every topology listed in `TOPOLOGIES`, `RUN_RANKS` selects the FPGAs, three per node, and `TOPOLOGIES`, `TESTS`, `SIZES` and `PKTS` take plus separated lists.
`TOPOLOGIES` defaults to `switch`, every topology runs with the same `RUN_RANKS`.

`FEC` selects the FEC mode at link up, `none` or `rs528`, its default `rs528` matches the Ethernet switch ports, `PFC_PRIORITY` selects the priority of the priority flow control cases.
`PORTS` runs the cases on the listed ports of every card, `0+1` uses both planes, and `WORK_DIR` replaces the work directory of the job.

`FIXED_LINKS=1` marks nodes whose ports are cabled to the Ethernet switch without the optical switch, the link step then leaves the cabling alone and only the switch and loopback topologies are possible.
`SWITCH_LAYOUT` defaults to `per_port` for separate VLANs, set it to `shared` for one VLAN.
This setting describes the switch configuration and does not change it.

Replace `YOUR_ACCOUNT` with the Slurm account.

```fish
sbatch --account=YOUR_ACCOUNT -N 1 -n 3 --ntasks-per-node=3 \
  --export=ALL,TESTS=bidir+multicast+unicast,RUN_RANKS=3,SIZES=1500,PKTS=1000,ITERATIONS=10,STRICT=1 \
  benchmarks/host/xrt/run.sh work/build-hw/ethernet_flow_test_hw.xclbin
```

Every case resets the cards, lets topomux connect their ports through the optical switch as its topology needs and runs the host under `mpirun`.
A failed link check skips the traffic cases of its topology.

Results land in `work/<job>-hw/<topology>/<test>/results.csv` and `link.csv`, `host.log` holds one summary line per rank and case.

A row fails when its port received damaged or marked frames, `--tolerate-link-errors` passes such a port when it missed at most that many frames and nothing else failed.

`--fec none|rs528|rs544` selects the FEC at link up, `--max-frame` the transmit limit of the kernels, a longer frame leaves cut and marked.
A sending row fails when the transmit limit cut its frames, the summary line counts them as `oversize`.

`--strict` makes the host exit with status 2 when any rank saw loss, errors, reordering or a timeout, the job exits with the status of the first failing case.
`--check-link` writes the link CSV and exits.

## Hardware Topologies

| Topology | Ranks | Path of a frame |
| --- | --- | --- |
| `switch` | At least two, one for `check_link` | Every port to the Ethernet switch. |
| `direct` | Even | Every port to the same port of the paired card without the switch. |
| `pair` | 1 | Port 0 to port 1 of the card, frames from port p arrive at port 1 - p. |
| `loopback` | 1 | Every port back into itself inside its transceiver, nothing reaches the link partner. |

## Hardware Cases

| Test | Topologies | Purpose |
| --- | --- | --- |
| `check_link` | All | Link state and FEC of every port. |
| `vlan_isolation` | `switch` | Broadcasts on each port number in turn, every matching port on another rank must receive the frames and every opposite port must receive none, both ports and strict mode are required. |
| `unicast`, `bidir` | All | Lossless baseline, `bidir` lets every port send and receive at once, strict. |
| `sizes` | All | Frame sizes from 32 to 9600 bytes, frames below 60 bytes arrive padded, 9600 bytes exceed the transmit limit of 9216 bytes and leave cut and marked. |
| `depth` | All | Bursts from one to a million frames into one receiver to find where loss starts. |
| `incast` | `switch` | Two to eight senders into one port. |
| `multicast` | `switch` | Every receiving port accepts all streams from rank zero, checking lossless multicast delivery. |
| `filter` | `switch` | Ports on half of the receiving ranks accept their matching stream and filter the other, remaining ranks filter both, at least three ranks, strict. |
| `soak` | All | A thousand bursts of a million frames in both directions, which tolerates link errors without FEC. |
| `gaps` | All | Both directions with a pause after every 16 frames, so frames of every size start into an empty TX FIFO. |
| `pause` | All | A receiver reading one beat in four cycles with global pause, which must stay lossless and send pause frames, without the switch its sender must also be paused, strict. |
| `pfc` | All | The same with priority flow control on `PFC_PRIORITY`, strict. |
| `nopause` | All | The same receiver without flow control, which must lose frames to show that the path congests. |
| `pfc_incast` | `switch` | Senders into one port with priority flow control, the switch must pause the senders, at least three ranks. |
| `late_receiver` | All | The receiver starts two seconds after the sender with priority flow control, which must hold every frame, strict. |
| `latency` | `switch`, `pair`, `loopback` | One frame at a time back to the own card, through the switch from one port of every card to its other port, strict. |
| `messages` | `switch`, `pair`, `loopback` | One message at a time on the path of `latency` with payloads from 64 bytes to 1 MiB, strict. |

The default matrix in `ci/matrix/hw-run.txt` defines 24 jobs with `FIXED_LINKS=1` and separate VLANs for the two port numbers.
CI defaults to `HPC_CI_ON_CACHE_HIT=skip`, so unchanged bitstreams and successful test results are reused even when jobs are retried.
CI runs the switch cases on both ports of all three cards of n2fpga01 and the loopback cases on both ports of one card.
The isolation case checks both directions with broadcast frames that the FPGA receive filters accept, so filtering cannot hide traffic between VLANs.
Its CSV labels `vlan_isolation_0` and `vlan_isolation_1` identify the sending port number.
The check verifies delivery and isolation, the numeric VLAN IDs must be checked on the switch.
`ci/check_matrix.py` validates both hardware matrices and rejects switched latency cases with separate VLANs.

Set the GitLab pipeline variable `PC2_HW_RUN_MATRIX` to `ci/matrix/hw-run-shared-vlan.txt` to select all 25 shared VLAN cases after configuring the switch accordingly.
That profile retains multicast reception from both sender ports and the switched `latency` and `messages` cases that return through the other port of the same card.
Both profiles retain transceiver loopback latency, message latency and message throughput.
`SWITCH_LAYOUT` is a matrix dimension, so shared and separate VLAN measurements have different cache keys.

The performance sweep uses frame sizes of 64, 128, 129, 256, 512, 1024, 1500, 4096 and 9000 bytes, matching the DCMAC sweep.
Message payload sizes cover every power of two from 64 bytes through 1 MiB.
The 9596 byte performance cases use transceiver loopback because the switch has a lower frame limit.
The switch uses priority flow control on priority 3 in both profiles, every active switch case except the frame size limit sweep runs strict.

The direct, pair and multi node cases stay in the matrix as comments for nodes behind the optical switch.
The CI pipeline and the evaluation book are described in the [library README](../../../README.md).
