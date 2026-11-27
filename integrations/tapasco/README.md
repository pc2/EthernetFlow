# TaPaSCo V80 integration

This plugin connects EthernetFlow to the TaPaSCo V80 platform.
The validated toolchains use DCMAC 2.5 with Vivado 2024.2.2 and DCMAC 3.0 with Vivado 2025.1.
Block design validation covers one, two and four ports in both Vivado versions.

Before image generation, the plugin sets the hard DCMAC attribute `CTL_RSVD7` to zero for immediate TREADY backpressure.

The [main README](../../README.md#dcmac-design) defines the DCMAC datapath, framing, buffering, flow control and runtime constraints.
The [host guide](../../host/rust/tapasco/README.md) covers Rust configuration and diagnostics, the [benchmark guide](../../benchmarks/device/tapasco/README.md) covers device builds and direct cable tests.

## Plugin setup

The integration requires the accompanying TaPaSCo changes in these Vivado files.

| File | Role |
| --- | --- |
| `common/ip.tcl` | It merges plugin platform component identifiers and rejects conflicting definitions. |
| `platform/common/plugins/sfpplus.tcl` | It records connected ports and keeps application streams in the application clock. |
| `platform/versal/plugins/dcmac.tcl` | It connects EthernetFlow ports, shared pause control and native MAC configuration. |
| `platform/v80/plugins/ethernetflow.tcl` | It loads the plugin from the EthernetFlow source directory. |

The reusable plugin lives in `plugin`, platform adaptations live in `patches`.
Benchmark composition and acknowledgement routing live in `benchmarks/device/tapasco`.
The base plugin can be used without the benchmark sources or host utilities.

Set `ETHERNETFLOW source` to the absolute EthernetFlow source directory.
Configure `SFPPLUS` for 200G with `ic_sync` false on every enabled port.
The PEs use the application clock, EthernetFlow packet FIFOs provide the clock crossings.

A feature configuration for one port has this form, replace the source path and PE identifier with the actual values.

```text
ETHERNETFLOW {"source":"/path/to/ethernetflow"}
SFPPLUS {
  "Mode":"200G",
  "Ports":[{"name":"network","physical_port":"0","mode":"singular","ic_sync":false}],
  "PEs":[{"ID":"packet_engine","Count":"1","mappings":[
    {"interface":"rx_axis","direction":"rx","port":"network"},
    {"interface":"tx_axis","direction":"tx","port":"network"}
  ]}]
}
```

## Clocks and resets

The plugin uses the TaPaSCo V80 transceiver, clock and reset infrastructure.
The wiring requires legacy GT block automation, DCMAC 3.0 explicitly selects `IS_GT_WIZ_OLD=1`.

The application clock also drives native DCMAC and GT management.
TaPaSCo generates the MAC clocks from that clock and supplies the resets for each domain.

| Clock | Frequency |
| --- | --- |
| Application | The supported range is 100 to 300 MHz. |
| MAC AXI | It runs at approximately 390.75 MHz. |
| DCMAC core | It runs at approximately 781.5 MHz. |

Application interfaces carry ordinary 1024 bit AXI streams with 128 keep bits, last, ready and one error bit.
The benchmark image uses a 250 MHz application clock.
Stream registers and FIFO behavior follow the [DCMAC design](../../README.md#dcmac-design).

The port RTL wrapper combines the host GT receive reset request with the platform startup reset.
The platform startup reset drives all six bits of the DCMAC 3.0 GT reset input, DCMAC 2.5 uses its scalar input.
Transmit reset and clock generation retain the TaPaSCo wiring.

GT reset status crosses into the application clock through two synchronizer stages.
Runtime reset sequencing follows the [common DCMAC initialization contract](../../README.md#initialization-and-resets).

## Platform components

The status core publishes the following platform components relative to the V80 platform base.

| Component | Offset | Size |
| --- | --- | --- |
| PLATFORM_COMPONENT_ETHERNETFLOW0 | 0x40000 | 0x1000 |
| PLATFORM_COMPONENT_ETHERNETFLOW1 | 0x50000 | 0x1000 |
| PLATFORM_COMPONENT_ETHERNETFLOW2 | 0x60000 | 0x1000 |
| PLATFORM_COMPONENT_ETHERNETFLOW3 | 0x70000 | 0x1000 |
| PLATFORM_COMPONENT_DCMAC0 | 0x100000 | 0x40000 |
| PLATFORM_COMPONENT_DCMAC1 | 0x140000 | 0x40000 |

Only enabled components appear.
Physical ports zero and one share DCMAC zero, physical ports two and three share DCMAC one.

DCMAC zero occupies `DCMAC_X1Y1` in clock region `X9Y6`, DCMAC one occupies `DCMAC_X0Y2` in clock region `X0Y7`.
Both hard blocks lie in SLR1, on opposite sides of the device.

The host reads common register 0x048 to find the native core and port, the [register map](../../README.md#dcmac-version-two) defines its fields and the GT reset controls.

With all four ports enabled, the V80 reference uses this mapping.

| Physical port | DCMAC core | Native port |
| --- | --- | --- |
| 0 | 0 | 0 |
| 1 | 0 | 2 |
| 2 | 1 | 2 |
| 3 | 1 | 0 |

The reversed order on the second core follows the board GT wiring.

The four port cable tests connect physical ports zero and two, and physical ports one and three.

## Block design validation

The `check_bd.tcl` script validates DCMAC and GT block design generation, host SmartConnect and component addresses for one, two or four ports.
Load the matching TaPaSCo module before running it.

```fish
vivado -mode batch \
    -source tests/integrations/tapasco/check_bd.tcl \
    -tclargs /path/to/tapasco/toolflow/vivado build/tapasco-bd 2
```

The [benchmark build](../../benchmarks/device/tapasco/README.md#device-build) performs full implementation and retains timing, clock, CDC and utilization reports.
Block design validation and behavioral simulation do not establish routed timing or physical link behavior for a new application.

## CI toolflow preparation

CI uses the installed `v80_tapasco_2026-08-31_a6263a01ba53` module and its matching runtime.
`prepare_toolflow.sh` copies its Vivado toolflow into a new workspace, applies the versioned patch and installs the plugin loader.

The patch targets TaPaSCo commit `a6263a01ba537245d0fc14308bba3cf56aa11b97`, a mismatch fails preparation.
The module installation is never modified.

The [general CI description](../../README.md#repository-testbenches-and-ci) covers the hardware matrix and combined report.
