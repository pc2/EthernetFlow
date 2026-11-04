set -euo pipefail
cmake -S "$CI_PROJECT_DIR/test" -B host-build -DBUILD_TARGET=hw -DFPGA_PLATFORM="$ETHERNET_FLOW_PLATFORM" \
  -DETHERNET_FLOW_PADDING_MODE="${PADDING_MODE:-1}"
cmake --build host-build --parallel 8 --target host
