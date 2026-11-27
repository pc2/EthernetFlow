#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
exec bash "$root/../../../host/rust/build.sh" "${1:?Specify the TaPaSCo runtime/libtapasco source directory.}" ethernetflow-ctl ethernetflow-bench
