# TaPaSCo benchmark host

Run these commands from the repository root with the [four port benchmark image](../../device/tapasco/README.md) loaded on an allocated FPGA.
The runtime sweep enables PFC priority three by default.
The [control utility guide](../../../host/rust/tapasco/README.md) covers standalone configuration and diagnostics.

## Running traffic

Build the benchmark and control utility with the matching TaPaSCo runtime.

```fish
bash benchmarks/host/tapasco/build.sh /path/to/tapasco/runtime/libtapasco
```

The programs are written to `build/tapasco-control/debug`, `CARGO_TARGET_DIR` selects another directory.

### Link preparation

Before port initialization, the runner prepares each selected DCMAC core for TREADY backpressure.
A nonzero native threshold is corrected only when every transmitter sharing that core is disabled and stopped.
This includes ports outside the selected cable pair, an already correct threshold is left unchanged.

The reuse links mode never changes this shared setting.

The runner initializes every selected transmitter before recovering receivers with lost alignment.
Recovery resets the affected GT receive datapaths, waits for all four lanes to finish reset, then resets reception on the associated DCMAC cores.
The runner checks receive alignment for 500 ms and initializes once per invocation.
Frame sizes and repetitions preserve link state, explicit recovery cases still exercise their requested resets.

Before each measurement, all receivers drain at full speed without acknowledgements until their streams remain idle for 50 ms.
The `--drain-idle-ms` option selects this interval, the host deadline also bounds draining.
The CSV reports `stale_frames` and `stale_bytes` separately, common counters are cleared after draining.

The control utility diagnose command reads the port state, native configuration, reset controls and current MAC, PCS and FEC status without changing configuration.

### Traffic selection

Both ends of each selected cable must be present, select 0,2 or 1,3 to isolate a pair.
The default runs both pairs in both directions with priority three flow control.
Frame sizes exclude FCS and include the 32 byte benchmark header.

```fish
build/tapasco-control/debug/ethernetflow-bench 0 \
    --ports 0,1,2,3 \
    --mode bidir \
    --sizes 64,1500,9000 \
    --packets 10000 \
    --csv paired.csv
```

Unicast sends from port zero to two and from port one to three, bidir and latency use both directions.
Latency measures from the first sender beat to the acknowledgement returned by the paired receiver.

The `--messages` option selects payload byte counts, `--packets` then counts messages instead of frames.
Message traffic supports unicast, bidir and latency modes.

The CSV reports message payload throughput and completed messages per second separately from frame throughput.
Payload throughput excludes the benchmark header, Ethernet overhead and padding.

### Validation and results

The runner checks frame and byte counts, payload errors, source identity, reordering, acknowledgements and FIFO drops.
Each invocation records the embedded image timestamp and tool versions.
Terminal tables show configuration, link health, delivery and performance results.

FEC samples before and after draining record link health before traffic starts.
Uncorrectable codewords, invalid counter intervals and alignment faults fail the case, corrected codewords remain informational.
Measurement failures retain kernel status words and native register diagnostics in the case log before another case runs.

The `--expect-loss` option requires loss with pause disabled, corrupt or reordered frames still fail.
The `--expect-pause` option requires receiver pause requests and honored pauses at the sender.

CSV files include kernel results and common counters for each port, receive throughput counts frame bytes excluding FCS over the receiver active cycles.
The application frequency comes from the image status core.

An existing CSV file is never overwritten.
Host completion polling has a deadline, an active kernel after a timeout requires reloading the image before another run.

## Direct cable suite

The default direct cable suite covers link checks, unicast, bidirectional traffic, frame sizes, oversized frames, burst depths, gaps, priority pause, delayed receivers, frame latency, message latency and message throughput.
It needs one allocated FPGA and no Ethernet switch or MPI.
Compatible cases reuse the initialized links, changing native frame limits requires initialization.
It stops on the first failed case and retains its CSV and log, suite_status.csv records each completed case and its exit status.

The optional third argument selects comma separated cases, soak is available separately.

```fish
bash benchmarks/host/tapasco/run.sh 0 build/paired-results check_link,bidir,latency
```

Omit the third argument to run the direct cable suite.
The sizes case uses valid frames from 32 through 9216 bytes, short frames arrive padded to 60 bytes.

The oversize case sends 9217 and 9600 byte frames and requires the transmit guard to truncate and mark every frame, with receive error marks and length errors.
DCMAC error code insertion can alter an aborted frame, so this case permits at most one payload mismatch per frame.

The performance sweep uses frame sizes of 64, 128, 129, 256, 512, 1024, 1500, 4096 and 9000 bytes, with 9596 bytes tested separately.
Message payload sizes cover every power of two from 64 bytes through 1 MiB, matching the CMAC sweep.
The message_throughput case streams 128 MiB of payload per port for each combination of message length and frame size.
The suite makes no minimum frame rate assertion.

## Soak

The soak case defaults to 1800 seconds and repeats bursts of 100 million 9596 byte frames in both directions on both cable pairs.
It initializes the links once and preserves link state between bursts, with brief gaps while the host prepares the next burst.
The final burst may extend the requested duration by up to one host timeout.

`SOAK_SECONDS` overrides the duration in seconds.

```fish
bash benchmarks/host/tapasco/run.sh 0 build/soak-results soak
```

Traffic cases sample native FEC statistics approximately every second and after each burst.
The software tick snapshots and clears the hardware interval counters, the CSV records their accumulated processed, corrected and uncorrectable codeword counts for each burst.

Latched PCS and FEC status is cleared after initialization and retained throughout the measurement, including between soak bursts.
Uncorrectable codewords, lost alignment or high symbol error rate fail the case.
Corrected codewords are reported without failing the case, a clean cable can complete the soak with none.

These tests observe FEC operation without injecting physical errors.

Message latency uses the internal acknowledgement stream, it does not measure a network round trip.
Switch replication, incast and multicast fanout require a separate topology.

## Extended suite

The extended suite uses the same bitstream and requires the updated Rust host programs.
It initializes all links once, then uses `--reuse-links` to change common pause and filter controls between measurements without resetting DCMAC, GT or packet FIFOs.
Unexpected link loss fails the run without automatic recovery.

FEC and PCS fault history persists across ordinary measurements, common traffic counters are cleared before each measurement.
Every successful case must finish its kernels before the next case begins.

```fish
bash benchmarks/host/tapasco/run_extended.sh 0 build/extended-results
```

The third argument optionally selects boundaries, pfc_priorities, backpressure, late_receiver, pairs, filters, recovery and continuous as comma separated cases.
The fourth argument can be `--dry-run` to validate the plan without accessing hardware.

The suite records commands, CSV results, logs and device diagnostics, and stops on its first failure.

| Case | Coverage |
| --- | --- |
| boundaries | Frame lengths around 512, 1024, 2048, 4096 and 8192 bytes, plus Ethernet and jumbo limits. |
| pfc_priorities | Each priority from zero through seven with a throttled receiver. |
| backpressure | Receiver intervals of 2, 8, 16 and 64 cycles with lossless priority pause. |
| late_receiver | Receiver start delays of 10 and 30 seconds with pause refresh and lossless delivery. |
| pairs | Each cable pair separately and both pairs together. |
| filters | Broadcast acceptance and rejection, wrong destination rejection, promiscuous acceptance and multicast membership. |
| recovery | Three deliberate receive reset and recovery cycles per physical port, followed by traffic on all four ports. |
| continuous | One invocation per kernel sending 4,294,967,295 frames of 9596 bytes per port. |

Filter rejection requires the exact number of hardware filtered frames and no application receive beats, the receiver ends through its expected idle timeout.
Multicast membership checks use table entries zero, fifteen and thirty one, including removal and acceptance of all group addresses.

Recovery tests hold one GT receiver in reset for 50 milliseconds while traffic is stopped, check that other receivers remain aligned, then reset the associated DCMAC receive core and verify every link before sending traffic.
The shared receive core reset affects both ports on that core, fault history is cleared after this deliberate recovery.
These resets test software recovery and do not emulate cable removal or physical bit errors.

The continuous case takes approximately 28 minutes at the measured jumbo throughput, with a 45 minute host deadline.
It starts each kernel once and samples FEC while traffic runs, progress is logged every 30 seconds.
The frame count reaches the unsigned 32 bit kernel limit, the kernels use 64 bit beat, byte and cycle counters.

## Runtime sweep

The default cable sweep runs RS544 with PFC priority three enabled.
Ordinary traffic cases share initialized links, changes to addresses, FEC, native pause timing or frame limits require initialization.
Explicit recovery tests retain their resets.
Disabled FEC remains selectable through `SWEEP_FECS`, receive alignment on the current links is not validated in that mode.
Disabled pause, global pause and other PFC priorities remain available through an explicit `SWEEP_PAUSES` selection.

It includes frame, message, latency, throughput, filter, recovery and boundary tests, pause timing changes, MAC changes, maximum frames and both truncation paths.
The default congestion tests require pause activity and lossless delivery with slow and delayed receivers.

Each configuration also runs the burst soak and continuous jumbo benchmarks.
The defaults include one thirty minute soak and one continuous run, approximately one hour plus the remaining tests.

```fish
bash benchmarks/host/tapasco/run_sweep.sh 0 build/runtime-sweep
```

Inspect the plan without opening a device.

```fish
bash benchmarks/host/tapasco/run_sweep.sh 0 build/runtime-sweep-plan --dry-run
```

The sweep uses the existing cable pairs zero to two and one to three and never allocates compute or loads a bitstream.
The caller must provide the FPGA allocation and loaded benchmark image.

Result directories must be new, each retains command lines, logs, binary hashes, case status and measurement CSV files.
Traffic failures do not stop later cases, any failure produces a nonzero final exit status.

An active kernel timeout returns exit status three and stops the sweep, the image must be reloaded before another run.
Host panics and signal termination also stop the sweep because kernel completion cannot be assumed.

A failed link configuration records a failure and a blocked traffic explanation, it is never counted as a successful measurement.

Dry runs validate plans without opening a device and identify themselves in the final result file.

The script `tests/integrations/tapasco/check_sweep.sh` checks failure reporting and abort behavior with simulated process results and a new result directory supplied as its argument.

### Sweep options

| Variable | Purpose |
| --- | --- |
| `SWEEP_FECS`, `SWEEP_PAUSES` | They select comma separated FEC and pause values. |
| `SWEEP_GROUPS` | It selects `basic`, `extended`, `flow`, `settings`, `maximum`, `soak`, `continuous`, `functional` or `performance`. |
| `SWEEP_RX_INTERVALS` | It selects comma separated receive intervals for the congestion tests, the default is `2,4,8,16,64`. |
| `SOAK_SECONDS` | It sets the burst soak duration. |
| `CONTINUOUS_PACKETS` | It sets the continuous frame count. |
| `CONTINUOUS_TIMEOUT_MS` | It sets the continuous run deadline. |
| `ETHERNETFLOW_BENCH`, `ETHERNETFLOW_CTL` | They select host binaries. |

The functional profile includes short acknowledgement checks, the performance profile runs the full latency and message measurements.

The basic and extended runners also accept benchmark options after their test selection, case specific options take precedence.
Measurement CSV rows identify FEC mode, whether FEC statistics are active, both pause enables, quanta, refresh, frame limits and source address.
