#!/usr/bin/env bash
set -euo pipefail
source_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
output=${1:-"$source_root/build/kernel-csim"}
mkdir -p -- "$output"
output=$(cd -- "$output" && pwd)
for width in 512 1024; do
    "${CXX:-g++}" -std=c++17 -O1 -Wall -Wno-unused-label -Wno-unknown-pragmas \
        -I"${XILINX_HLS:?Load the matching Vitis module.}/include" -I"$source_root/include" -I"$source_root/benchmarks/kernels" \
        -DETHERNET_FLOW_TEST_DATA_WIDTH="$width" \
        -o "$output/kernel-csim-$width" "$source_root/tests/hls/tb_kernels.cpp" \
        "$source_root/benchmarks/kernels/eth_send.cpp" "$source_root/benchmarks/kernels/eth_recv.cpp"
    "$output/kernel-csim-$width" "$output/frames-$width.bin"
done
cmp "$output/frames-512.bin" "$output/frames-1024.bin"
echo "PASS: Both stream widths produce identical Ethernet frames."
