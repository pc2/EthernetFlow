set -euo pipefail
cmake -S "$CI_PROJECT_DIR/test" -B host-build -DBUILD_TARGET=hw -DFPGA_PLATFORM="$ETHERNET_FLOW_PLATFORM"
cmake --build host-build --parallel 8 --target host
