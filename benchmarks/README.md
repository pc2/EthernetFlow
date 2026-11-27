# Benchmarks

`kernels` contains the shared Ethernet frame generator, receiver and benchmark protocol.
The same kernels support 512 bit CMAC and 1024 bit DCMAC application streams.

| Platform | Device build | Host application |
| --- | --- | --- |
| U280 with CMAC | [Vitis](device/vitis/README.md) links the device design. | [XRT](host/xrt/README.md) runs the benchmarks. |
| V80 with DCMAC | [TaPaSCo](device/tapasco/README.md) composes the device design. | [TaPaSCo](host/tapasco/README.md) runs the benchmarks. |

Each device build is separate from the reusable EthernetFlow integration.

Both hosts consume the shared benchmark protocol and write results for `analysis`.
Host executables are applications that depend on the libraries under `host` at the repository root.
