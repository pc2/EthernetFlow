# Vitis integration

This integration packages CMAC EthernetFlow kernels for hardware, hardware emulation and software emulation.
The Makefile controls generation and packaging, `tcl` contains the Vivado scripts, `rtl` contains the kernel top template and `hls` contains the software emulation kernel.
Shared datapaths and emulation components remain under `rtl` at the repository root.
Board definitions remain under `boards`.

Applications can use the root `ethernet_flow.mk` or `cmake/FindEthernetFlow.cmake` entry points.
The root Makefile exposes `ethernet_hw`, `ethernet_hw_emu`, `ethernet_sw_emu` and `ethernet_switch`.
These targets package EthernetFlow without the benchmark kernels.
The [general build documentation](../../README.md) defines parameters and interfaces.

The [Vitis benchmark image](../../benchmarks/images/vitis/README.md) links the packaged kernels with traffic generators and receivers.
The [XRT host backend](../../host/README.md) provides runtime access to those images.
Vitis image construction and XRT device access are separate dependencies.
