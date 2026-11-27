# Vitis benchmark device design

This project links EthernetFlow with one sender and one receiver per CMAC port.
It uses the shared [benchmark kernels](../../kernels) with 512 bit streams.
The [XRT benchmark host](../../host/xrt/README.md) provides traffic cases and measurement output.

## Configure and build

Configure from the repository root.

```fish
cmake -S benchmarks/device/vitis -B work/build -DBUILD_TARGET=hw
```

Build the image inside a compute allocation.

```fish
cmake --build work/build --target xclbin
```

The `host` target builds the XRT benchmark application into the same build directory.

```fish
cmake --build work/build --target host
```

Set `ETHERNET_FLOW_BUILD_HOST=OFF` during configuration when only the image is needed.
The [Vitis integration](../../../integrations/vitis/README.md) packages the EthernetFlow kernels independently of this benchmark image.

## Emulation

| `BUILD_TARGET` | EthernetFlow implementation |
| --- | --- |
| `hw` | It uses the physical CMAC. |
| `hw_emu` | It uses the shared RTL with the DPI MAC stub. |
| `sw_emu` | It uses the software pipe kernel. |

Configure a separate emulation build directory.

```fish
cmake -S benchmarks/device/vitis -B work/emu -DBUILD_TARGET=sw_emu
```

Build the image, host, device description and software switch.

```fish
cmake --build work/emu --target xclbin host emconfig switch
```

Copy the switch beside the image before using the [emulation runner](../../host/xrt/README.md#run).

```fish
cp work/emu/ethernet-flow/ethernet_switch work/emu/
```

## Cluster submission

The hardware build wrapper uses the CI environment and writes `work/build-hw/ethernet_flow_test_hw.xclbin`.
Submit it from the repository root and replace `YOUR_ACCOUNT` with the Slurm account.

```fish
sbatch --account=YOUR_ACCOUNT benchmarks/device/vitis/build.sh
```
