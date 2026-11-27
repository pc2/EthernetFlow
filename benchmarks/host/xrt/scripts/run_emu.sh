#!/usr/bin/env bash
# run_emu.sh <sw_emu|hw_emu> <loopback|direct|switch|pair> <ranks> [host args...]
# Lays out the emulated links with topomux, starts the software switch for the switch topology and runs one host per rank.
# BUILD_DIR holds the host, the image, emconfig.json and ethernet_switch, the links directory is created inside it.
# LINKS_PER_FPGA sets how many ports of every rank the topology connects, pair always connects port 0 with port 1.
set -euo pipefail

target="${1:?usage: run_emu.sh <sw_emu|hw_emu> <loopback|direct|switch|pair> <ranks> [host args...]}"
topology="${2:?usage: run_emu.sh <sw_emu|hw_emu> <loopback|direct|switch|pair> <ranks> [host args...]}"
ranks="${3:?usage: run_emu.sh <sw_emu|hw_emu> <loopback|direct|switch|pair> <ranks> [host args...]}"
links_per_fpga="${LINKS_PER_FPGA:-1}"
shift 3
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
build_dir="$(cd "${BUILD_DIR:-$PWD}" && pwd)"
links="$build_dir/links-$$"
topomux="$script_dir/../../../../tools/topomux"

case "$topology" in
    loopback|direct|switch|pair) ;;
    *)
        echo "unsupported topology $topology" >&2
        exit 2
        ;;
esac

rm -rf "$links"
mkdir -p "$links"
"$topomux" "$topology" "$ranks" --links-per-fpga "$links_per_fpga" --backend emulation --base-dir "$links" | bash -e

switch_pid=
if [[ "$topology" == switch ]]; then
    "$build_dir/ethernet_switch" "$links/eth" --trace > "$build_dir/switch.log" 2>&1 &
    switch_pid=$!
fi

cleanup() {
    status=$?
    if [[ -n "$switch_pid" ]]; then
        kill "$switch_pid" 2>/dev/null || true
        wait "$switch_pid" 2>/dev/null || true
    fi
    if (( status == 0 )); then
        rm -rf "$links"
    else
        echo "preserving the failed emulation directory $links" >&2
    fi
}
trap cleanup EXIT

export XCL_EMULATION_MODE="$target"
export ETHERNET_FLOW_PIPE_DIR="$links"
export EMCONFIG_PATH="$build_dir"
mpirun --oversubscribe -x XCL_EMULATION_MODE -x ETHERNET_FLOW_PIPE_DIR -x EMCONFIG_PATH -np "$ranks" \
    "$script_dir/emu_rank.sh" "$build_dir" "$target" "$@"
