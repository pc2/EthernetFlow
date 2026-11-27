# Vitis benchmark images

This project links EthernetFlow with one sender and one receiver per CMAC port.
It uses the shared [benchmark kernels](../../kernels) with 512 bit streams.
The [XRT benchmark host](../../host/xrt/README.md) provides traffic cases and measurement output.

Configure with `cmake -S benchmarks/images/vitis -B work/build -DBUILD_TARGET=hw` from the repository root.
Build the image with `cmake --build work/build --target xclbin` inside a compute allocation.
The `host` target builds the XRT benchmark application into the same build directory.
Set `ETHERNET_FLOW_BUILD_HOST=OFF` when only the image is needed.

`BUILD_TARGET` accepts `hw`, `hw_emu` and `sw_emu`.
Emulation also needs the `emconfig` and `switch` targets.
The [Vitis integration](../../../integrations/vitis/README.md) packages the EthernetFlow kernels independently of this benchmark image.

The hardware build wrapper uses the CI environment and writes `work/build-hw/ethernet_flow_test_hw.xclbin`.
Submit it from the repository root.

```fish
sbatch -A <account> benchmarks/images/vitis/build.sh
```
