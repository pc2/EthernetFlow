# EthernetFlow Validation

The validation measures the raw Ethernet path of an Alveo U280, the EthernetFlow kernel on QSFP0 behind the PC2 Ethernet switch.
It answers how many frames arrive, where they get lost and how fast the link runs, without any transport protocol on top.
The results validate the library and feed the switched Ethernet path of the streaming collectives router.
All commands run from the repository root.

## Measurement

Two HLS kernels sit next to the EthernetFlow kernel, `eth_send` drives its transmit stream and `eth_recv` drains its receive stream.
The sender writes complete Ethernet frames with a 14 byte header, a 16 byte benchmark header at byte 16 and a deterministic payload pattern from byte 32.
The benchmark header carries a magic word, a sequence number per sender, the frame size and the sender rank.
Every payload lane is a function of the sequence number, the beat index and the lane, so no memory is read while sending and every received byte is checked in the kernel.

The receiver accepts frames for its own MAC, the group MAC and broadcast with the benchmark ethertype and counts everything else as foreign.
Before every case the receiver drains frames that arrived after the previous kernel exited and reports them as stale frames.
It keeps one expected sequence number per source, so losses, reorderings and the first lost sequence are counted per sender in incast and multicast traffic.
It also counts header, payload and length errors, bytes and beats, cycles from the first to the last beat and total cycles, and copies the first beats into a capture buffer.
It ends when the expected frame count arrived or when the stream stayed idle for the configured time, so a lost frame never hangs a run.
The sender counts frames, beats, stalled cycles while the kernel withholds ready and its active cycles.
Both kernels write their counters to a small status buffer that the host reads after each case.

The host samples the MAC statistics of the kernel around every case, good and bad packets and bytes, FCS errors, undersize, oversize, fragment and jabber counts, pause frames in both directions, frames dropped at the receive FIFO and the pause requests the kernel raised, plus the link state bits.
Rank zero gathers all records and writes one CSV row per rank and case, the throughput columns come from the receiver cycle counters and the kernel clock recorded in the xclbin.

## Traffic Patterns

| Mode | Senders | Receivers |
| --- | --- | --- |
| `unicast` | Rank zero sends to rank one. | Rank one. |
| `bidir` | Every rank sends to the next rank. | Every rank. |
| `multicast` | Rank zero sends to the group MAC. | Every other rank. |
| `incast` | Every other rank sends to rank zero. | Rank zero expects the sum of all senders. |

A run takes lists of frame sizes and frame counts and measures their cross product, each case repeats its burst for the given iterations.
A link counts as up once it stays aligned without local or remote fault for half a second.
Before the measurement every rank broadcasts a few frames so the switch learns all MAC addresses, then sends a few frames to the next rank, and a frame that arrives at a third rank shows that the switch still floods the address.
A switch port starts forwarding a few seconds after link up and learning lags behind forwarding, so the rounds repeat until both checks pass on every rank or `--warmup-timeout-ms` expires, and the host prints the rounds and seconds it took.
With one rank the sender feeds its own receiver.

## Build

```bash
source env.sh
cmake -S test -B work/build -DBUILD_TARGET=hw
cmake --build work/build --target host xclbin
```

The build packages the EthernetFlow kernels through `find_package(EthernetFlow)` into `work/build/ethernet-flow` and links the kernel of port 0 with the two HLS kernels.
`BUILD_TARGET=sw_emu` links the pipe kernel of the library instead, `BUILD_TARGET=hw_emu` the RTL kernel with its DPI stub, both builds add `emconfig.json` and the software switch.
`ETHERNET_FLOW_PADDING_MODE` selects the padding of short frames, the test runs on QSFP port 0.
Synthesis runs on the compute partition, `sbatch -A <account> test/scripts/slurm/hw-build.sh` writes the image to `work/build-hw/ethernet_flow_test_hw.xclbin`.
Both sbatch wrappers find the repository through the Slurm submit directory, so submit them from the repository root.

## Run

Emulation runs on the login node and checks the kernels and the host without hardware.
`run_emu.sh` lays out the emulated links with topomux through the pinned launcher `tools/topomux`, which needs `uv`, loopback connects every rank to itself, direct connects rank pairs without a switch, and switch starts the software switch of the library on the Ethernet switch device of the topology, then it runs one host per rank under `mpirun`.

```bash
source env.sh
cmake -S test -B work/emu -DBUILD_TARGET=sw_emu
cmake --build work/emu --target xclbin emconfig switch host
cp work/emu/ethernet-flow/ethernet_switch work/emu/
BUILD_DIR=work/emu test/scripts/run_emu.sh sw_emu direct 2 --mode bidir --sizes 64,1500 --packets 1,100 \
  --idle-timeout-ms 200 --strict
```

The CI command files `ci/emu-build.sh` and `ci/emu-run.sh` take `TARGET`, `TOPOLOGY`, `RUN_RANKS` and the case from the environment, `ci/matrix/emu-run.txt` lists the combinations.
In hw_emu the idle timeout and the drain idle time count simulated cycles, so both stay at a millisecond, `--idle-timeout-ms 1 --drain-idle-ms 1`.
The host polls the kernel state instead of blocking in `xrt::run::wait`, which sleeps for its whole timeout in hw_emu.

Hardware runs need an FPGA allocation and use the same command files as CI.
One job runs a link check per requested topology and then the cases listed in `TESTS`, `RUN_RANKS` selects the FPGAs, three per node, and `TESTS`, `SIZES` and `PKTS` take plus separated lists.
`RS_FEC` set to 0 or 1 selects RS-FEC at link up, the Ethernet switch ports run without it.

```bash
sbatch -A <account> -N 1 -n 3 --ntasks-per-node=3 \
  --export=ALL,TESTS=bidir+multicast+unicast,RUN_RANKS=3,SIZES=1500,PKTS=1000,ITERATIONS=10,STRICT=1 \
  test/scripts/slurm/hw-run.sh work/build-hw/ethernet_flow_test_hw.xclbin
```

Every case resets the cards, lets topomux connect their QSFP0 ports to the Ethernet switch through the optical switch, `direct` pairs them instead, and runs the host under `mpirun`.
A failed link check skips the traffic cases of its topology.
Results land in `work/<job>-hw/<test>/results.csv` and `link.csv`, `host.log` holds one summary line per rank and case.
`--strict` makes the host exit with status 2 when any rank saw loss, errors, reordering or a timeout, the job exits with the status of the first failing case.
`--check-link` writes the link CSV and exits.

## Hardware Cases

| Test | Ranks | Purpose |
| --- | --- | --- |
| `check_link` | 3 | Link state and RS-FEC of every card on one node. |
| `check_direct` | 2 | Link state of a point to point optical link between two cards. |
| `unicast`, `bidir` | 2 | Lossless baseline at 1500 bytes, strict. |
| `direct` | 2 | The same traffic over a point to point optical link without the switch, strict. |
| `bidir` | 3, 6, 9 | Every port sending and receiving at once around the switch. |
| `sizes` | 2 | Frame sizes from 64 to 9600 bytes to find the size limit of the MAC and the switch. |
| `depth` | 2 | Bursts from one to a million frames into one receiver to find where loss starts. |
| `incast` | 3, 5, 9 | Two to eight senders into one port. |
| `multicast` | 3, 5, 9 | One sender replicated to two to eight ports. |
| `soak` | 2 | A thousand bursts of a million frames in both directions. |

The matrix in `ci/matrix/hw-run.txt` defines 17 jobs, `ci/check_matrix.py` validates it.
The CI pipeline and the evaluation book are described in the [library README](../README.md).
