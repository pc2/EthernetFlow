#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
runtime=${1:?Specify the TaPaSCo runtime/libtapasco source directory.}
runtime=$(cd -- "$runtime" && pwd)
shift
if [[ ! -f "$runtime/Cargo.toml" ]]; then
    echo "The runtime directory must contain Cargo.toml." >&2
    exit 1
fi
if (( $# == 0 )); then set -- ethernetflow-ctl; fi
export CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-"$root/build/tapasco-control"}
args=(--locked --manifest-path "$root/Cargo.toml" --config "patch.crates-io.tapasco.path=\"$runtime\"" --jobs 4 -p ethernetflow-common)
for package in "$@"; do args+=(-p "$package"); done
cargo test "${args[@]}"
cargo build "${args[@]}"
