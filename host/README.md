# Host libraries

`cpp/common` contains the register interface, shared types and CMAC control logic.
`cpp/xrt` implements register access through XRT and the software emulation transport.
The public `include/EthernetFlow.hpp` header keeps the existing API and includes the XRT backend unless `ETHERNET_FLOW_NO_XRT` is defined.
The common header also supports injected register interfaces and the existing core and port abstractions.
C++ native DCMAC control is not implemented yet.

`rust/common` contains the register interface, types and DCMAC control logic without a runtime dependency.
`rust/tapasco` provides device discovery, platform component access and the [control utility](rust/tapasco/README.md).
The root Cargo workspace shares one lockfile across these libraries and the benchmark application.

A future VRT backend can implement the register interface and reuse the relevant MAC controller.
Benchmark scheduling and result collection belong to [benchmark hosts](../benchmarks/README.md).
