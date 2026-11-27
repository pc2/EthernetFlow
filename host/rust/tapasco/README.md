# TaPaSCo Rust host

The Rust host uses the existing TaPaSCo runtime and platform component APIs.
It provides `ethernetflow-ctl` for configuration and diagnostics.

The [benchmark application](../../../benchmarks/host/tapasco/README.md) uses this library to run the traffic kernels.
The [main README](../../../README.md#dcmac-design) defines DCMAC framing, limits, FEC, pause and reset requirements.

## Build

The build requires Rust, protoc and the `runtime/libtapasco` source directory matching the installed TaPaSCo version.
Run from the EthernetFlow repository.

```fish
bash host/rust/tapasco/build.sh /path/to/tapasco/runtime/libtapasco
```

The script runs the common and TaPaSCo host tests and builds `ethernetflow-ctl` under `build/tapasco-control/debug`.
`CARGO_TARGET_DIR` selects another build directory.

## Device and port selection

The first numeric argument is the TLKM device identifier reported by `list`.
The second is the physical port from zero through three, the host resolves its native DCMAC through platform component registers.
The [platform component map](../../../integrations/tapasco/README.md#platform-components) describes that mapping.

```fish
build/tapasco-control/debug/ethernetflow-ctl list
```

## Port initialization

Commands require exclusive TaPaSCo device access.

Run `prepare-core` once per DCMAC before port initialization when its native backpressure threshold is nonzero.
The physical port selects the core, every EthernetFlow transmitter on that core must be disabled and stopped.

The operation sets the shared threshold to zero and verifies readback, it does nothing if the value is already zero.
It leaves port controls and resets unchanged and refuses to modify a core with an enabled transmitter.

Initialize both ends of each cable before starting traffic.

```fish
build/tapasco-control/debug/ethernetflow-ctl 0 0 prepare-core
```

Initialize the selected physical port with its own address and PFC priority.

```fish
build/tapasco-control/debug/ethernetflow-ctl 0 0 init 02:00:00:00:00:01 3
```

Initialization accepts the chosen unicast address and broadcasts, clears multicast memberships and enables transmission.
The final argument selects the pause priority, the default is PFC priority three.

The operation flushes the selected port and refuses already asserted port, core, channel or SerDes resets and incompatible FCS settings.
It leaves shared DCMAC and GT resets unchanged.

A failure after stopping transmission leaves it disabled and preserves reset controls at the failed stage for inspection.

## Settings API

The Rust `Settings` type configures one physical port through `hardware::initialize_settings`.
Serialize operations on ports sharing a DCMAC because they access the same native register aperture.

Settings cover the own address, multicast memberships, filter controls, native FEC, independent receive and transmit pause enables, pause priority, quanta, refresh and frame limits.

| Operation | Functions |
| --- | --- |
| Shared core initialization | `prepare_core`. |
| Configuration | `initialize_settings`, `read_settings`, `update_settings`. |
| Address and FEC | `set_address`, `set_fec`. |
| Pause | `set_rx_pause`, `set_tx_pause`, `set_pause_priority`, `set_pause_timing`. |
| Frame limits | `set_frame_limits`. |
| Receive filtering | `set_filter`, `set_broadcast`, `set_all_groups`, `join_group`, `leave_group`. |

Setters reconfigure and flush the selected port, application and peer traffic must be stopped first.
FIFO depths, pause occupancy thresholds and manual hardware pause requests are outside this runtime API.

The `configure` command applies a complete configuration, `set` changes one setting on an initialized port.
The `settings` command reads back the configuration, `status` reports common counters, actual native FEC and live alignment.

```fish
build/tapasco-control/debug/ethernetflow-ctl 0 0 configure 02:00:00:00:00:01 \
    --fec rs544 \
    --pause 3 \
    --max-frame 9596 \
    --rx-max-frame 9600
```

Change one setting on an initialized port with stopped traffic.

```fish
build/tapasco-control/debug/ethernetflow-ctl 0 0 set rx-pause off
```

Read the status and counters.

```fish
build/tapasco-control/debug/ethernetflow-ctl 0 0 status
```

## Diagnostics and recovery

`diagnose` reads native configuration, resets and current MAC, PCS and FEC status without changing configuration.
`trace-init` takes the same arguments as `init` and samples both native ports between initialization steps, adding one millisecond of settling time per sample.

`disable` stops transmission at a frame boundary, `clear-counters` clears only the EthernetFlow counters.

Run recovery with stopped application traffic and after transmit initialization has finished on both ends of the cable.
`recover-rx` flushes and resets the selected native receiver when alignment is lost.
It requires 500 milliseconds of stable PCS alignment within five seconds and FEC alignment when FEC is enabled.
It leaves transmit, shared core and GT resets unchanged.

`reset-rx-core` resets reception on every port sharing the selected DCMAC, traffic must be stopped on all affected ports.
It restores active channel reset controls and requires a separate alignment check.
Active channels follow the image component map, unused channels remain flushed and held in receive SerDes reset.

`recover-link` performs GT receive recovery followed by a shared DCMAC receive reset when the selected port is unaligned.
It requires GT receive reset capability and stopped application traffic on every port sharing that DCMAC.
The [initialization contract](../../../README.md#initialization-and-resets) describes the native reset requirements.
