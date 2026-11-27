set -euo pipefail
cmake -S "$CI_PROJECT_DIR/benchmarks/images/vitis" -B . -DETHERNET_FLOW_BUILD_HOST=OFF -DBUILD_TARGET="$TARGET" -DFPGA_PLATFORM="$ETHERNET_FLOW_PLATFORM"
cmake --build . --parallel 8 --target xclbin emconfig switch
cp ethernet-flow/ethernet_switch .
