set -euo pipefail
cmake -S "$CI_PROJECT_DIR/test" -B . -DBUILD_TARGET=hw -DFPGA_PLATFORM="$ETHERNET_FLOW_PLATFORM"
cmake --build . --parallel 32 --target xclbin
