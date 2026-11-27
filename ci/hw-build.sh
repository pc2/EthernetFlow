set -euo pipefail
cmake -S "$CI_PROJECT_DIR/benchmarks/images/vitis" -B . -DETHERNET_FLOW_BUILD_HOST=OFF -DBUILD_TARGET=hw -DFPGA_PLATFORM="$ETHERNET_FLOW_PLATFORM"
cmake --build . --parallel 32 --target xclbin
