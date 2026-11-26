#!/usr/bin/env bash
set -euo pipefail
source_root=${1:?Specify the installed TaPaSCo source directory.}
destination=${2:?Specify a new toolflow directory.}
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
if [[ -e "$destination" ]]; then
    echo "The toolflow directory must be new: $destination" >&2
    exit 1
fi
mkdir -p "$destination/toolflow"
cp -R --no-preserve=ownership "$source_root/toolflow/vivado" "$destination/toolflow/"
chmod -R u+rwX "$destination/toolflow"
patch -d "$destination" -p1 --batch --forward --fuzz=0 --dry-run < "$root/patches/tapasco-v80.patch"
patch -d "$destination" -p1 --batch --forward --fuzz=0 < "$root/patches/tapasco-v80.patch"
cp "$root/patches/loader.tcl" "$destination/toolflow/vivado/platform/v80/plugins/ethernetflow.tcl"
