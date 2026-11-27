# Benchmarks

`kernels` contains the shared Ethernet frame generator, receiver and benchmark protocol.
The same kernels support 512 bit CMAC and 1024 bit DCMAC application streams.

`images/vitis` links a U280 benchmark image through the Vitis integration.
`images/tapasco` composes a V80 benchmark image through the TaPaSCo plugin.
Each image recipe is separate from the reusable EthernetFlow integration.

The [XRT host](host/xrt/README.md) runs the CMAC benchmarks.
The [TaPaSCo host](host/tapasco/README.md) runs the DCMAC benchmarks.
Both hosts consume the shared benchmark protocol and write results for `analysis`.
Host executables are applications that depend on the libraries under `host` at the repository root.
