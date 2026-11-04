set -euo pipefail
cmake -S "$CI_PROJECT_DIR/test" -B . -DBUILD_TARGET=hw -DFPGA_PLATFORM="$ETHERNET_FLOW_PLATFORM" \
  -DETHERNET_FLOW_PADDING_MODE="$PADDING_MODE"
cmake --build . --parallel 32 --target xclbin
