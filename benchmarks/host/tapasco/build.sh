#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
runtime=${1:?Specify the TaPaSCo runtime/libtapasco source directory.}
runtime=$(cd -- "$runtime" && pwd)
if [[ ! -f "$runtime/Cargo.toml" ]]; then
    echo "The runtime directory must contain Cargo.toml." >&2
    exit 1
fi
export CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-"$root/../../../build/tapasco-control"}
cargo test --locked --manifest-path "$root/../../../Cargo.toml" --workspace --config "patch.crates-io.tapasco.path=\"$runtime\"" --jobs 4
cargo build --locked --manifest-path "$root/../../../Cargo.toml" -p ethernetflow-ctl -p ethernetflow-bench --config "patch.crates-io.tapasco.path=\"$runtime\"" --jobs 4
