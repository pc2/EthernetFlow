#!/usr/bin/env bash
#SBATCH -p fpga
#SBATCH -t 00:30:00
#SBATCH --constraint=xilinx_u280_xrt2.16
#SBATCH --exclude=n2fpga01,n2fpga02,n2fpga04,n2fpga08,n2fpga09,n2fpga12
# Runs the link checks and then the listed hardware cases in one allocation with the CI command files, see the README for the sbatch call.
set -euo pipefail

xclbin="${1:?path to ethernet_flow_test_hw.xclbin required}"
: "${RUN_RANKS:?RUN_RANKS required}"
export SIZES="${SIZES:-1500}" PKTS="${PKTS:-1000}" ITERATIONS="${ITERATIONS:-1}" STRICT="${STRICT:-0}" FEC="${FEC:-rs528}"
export PFC_PRIORITY="${PFC_PRIORITY:-3}"
# Slurm runs a copy of this script from its spool directory, the submit directory is the repository root.
export CI_PROJECT_DIR="${CI_PROJECT_DIR:-${SLURM_SUBMIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}}"
[[ -f "$CI_PROJECT_DIR/env.sh" ]] || { echo "env.sh not found in $CI_PROJECT_DIR, submit from the repository root" >&2; exit 1; }
source "$CI_PROJECT_DIR/env.sh"

# TOPOLOGIES and TESTS list the topologies and the cases separated by plus signs, every topology runs with RUN_RANKS ranks.
# Every topology runs its link check and then the cases, without any case only the link checks run.
topologies="${TOPOLOGIES:-switch}"
tests=(check_link)
for test in ${TESTS//+/ }; do
  [[ "$test" == check_link ]] || tests+=("$test")
done

work="${WORK_DIR:-$CI_PROJECT_DIR/work/${SLURM_JOB_ID:-local}-hw}"
mkdir -p "$work"
cp "$xclbin" "$work/ethernet_flow_test_hw.xclbin"
cd "$work"
bash "$CI_PROJECT_DIR/ci/hw-host.sh"

# Every case runs in its own directory and shares the host build and the image.
# Traffic cases are pointless while a link is down, so a failed link check skips the cases of its topology.
status=0
for topology in ${topologies//+/ }; do
  skip=0
  for test in "${tests[@]}"; do
    if (( skip )); then
      echo "=== $topology $test skipped after a failed link check"
      continue
    fi
    dir="$work/$topology/$test"
    mkdir -p "$dir"
    ln -sfn ../../host-build "$dir/host-build"
    ln -sfn ../../ethernet_flow_test_hw.xclbin "$dir/ethernet_flow_test_hw.xclbin"
    echo "=== $topology $test ranks=$RUN_RANKS sizes=$SIZES packets=$PKTS iterations=$ITERATIONS strict=$STRICT"
    case_status=0
    (cd "$dir" && TOPOLOGY="$topology" TEST="$test" bash "$CI_PROJECT_DIR/ci/hw-run.sh") || case_status=$?
    echo "=== $topology $test exit $case_status"
    if [[ "$case_status" -ne 0 ]]; then
      [[ "$status" -ne 0 ]] || status=$case_status
      [[ "$test" != check_link ]] || skip=1
    fi
  done
done
exit "$status"
