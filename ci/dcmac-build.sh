set -euo pipefail
bash "$CI_PROJECT_DIR/integrations/tapasco/prepare_toolflow.sh" "$TAPASCO_HOME" "$PWD/tapasco"
export ETHERNETFLOW_BUILD_DIR="$PWD/synthesis"
bash "$CI_PROJECT_DIR/integrations/tapasco/build_benchmark.sh" "$CI_PROJECT_DIR" "$PWD/tapasco" "$TOOLCHAIN"
mapfile -t images < <(find synthesis/compose -type f -name '*.pdi')
if (( ${#images[@]} != 1 )); then
    echo "Expected one completed image, found ${#images[@]}." >&2
    exit 1
fi
composition=$(dirname -- "${images[0]}")
cp "${images[0]}" ethernetflow.pdi
cp "$composition/tapasco_status.json" image-status.json
cp synthesis/toolchain.txt toolchain.txt
mkdir reports
cp "$composition/timing.txt" "$composition/utilization.txt" reports/
find "$composition" -maxdepth 1 -type f -name '*.rpt' -exec cp '{}' reports/ \;
sha256sum ethernetflow.pdi > image.sha256
jq -e --argjson year "${TOOLCHAIN%.*}" --argjson release "${TOOLCHAIN#*.}" \
    '.Versions | any(.Software == "Vivado" and .Year == $year and .Release == $release)' image-status.json
