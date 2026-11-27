# Benchmarks

`kernels` contains the shared Ethernet frame generator, receiver and benchmark protocol.
The same kernels support 512 bit CMAC and 1024 bit DCMAC application streams.

| Platform | Image recipe | Host application |
| --- | --- | --- |
| U280 with CMAC | [Vitis](images/vitis/README.md) builds the image. | [XRT](host/xrt/README.md) runs the benchmarks. |
| V80 with DCMAC | [TaPaSCo](images/tapasco/README.md) composes the image. | [TaPaSCo](host/tapasco/README.md) runs the benchmarks. |

Each image recipe is separate from the reusable EthernetFlow integration.

Both hosts consume the shared benchmark protocol and write results for `analysis`.
Host executables are applications that depend on the libraries under `host` at the repository root.
