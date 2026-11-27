set -euo pipefail
cmake -S "$CI_PROJECT_DIR/benchmarks/host/xrt" -B host-build
cmake --build host-build --parallel 8 --target host
