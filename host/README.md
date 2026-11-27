# Host libraries

## C++

| Directory | Responsibility |
| --- | --- |
| `cpp/common` | It provides the register interface, shared types and CMAC control logic. |
| `cpp/xrt` | It implements register access through XRT and the software emulation transport. |

The public `include/EthernetFlow.hpp` header keeps the existing API and includes the XRT backend unless `ETHERNET_FLOW_NO_XRT` is defined.
The common header also supports injected register interfaces and the existing core and port abstractions.

C++ native DCMAC control is not implemented yet.

## Rust

| Directory | Responsibility |
| --- | --- |
| `rust/common` | It provides the register interface, types and DCMAC control logic without a runtime dependency. |
| `rust/tapasco` | It provides device discovery, platform component access and the [control utility](rust/tapasco/README.md). |

The root Cargo workspace shares dependency declarations and one lockfile across these libraries and the benchmark application.
Their build wrappers use `rust/build.sh` to select packages and the matching installed TaPaSCo runtime.

## Runtime boundaries

A future VRT backend can implement the register interface and reuse the relevant MAC controller.

Benchmark scheduling and result collection belong to [benchmark hosts](../benchmarks/README.md).
