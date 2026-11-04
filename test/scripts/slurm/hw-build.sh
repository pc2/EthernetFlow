#!/usr/bin/env bash
#SBATCH -p normal
#SBATCH -q fpgasynthesis
#SBATCH -t 08:00:00
#SBATCH --cpus-per-task=32
#SBATCH --mem=64G
# Synthesizes the hardware image with the CI command file into work/build-hw.
set -euo pipefail

export PADDING_MODE="${PADDING_MODE:-1}"
# Slurm runs a copy of this script from its spool directory, the submit directory is the repository root.
export CI_PROJECT_DIR="${CI_PROJECT_DIR:-${SLURM_SUBMIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}}"
[[ -f "$CI_PROJECT_DIR/env.sh" ]] || { echo "env.sh not found in $CI_PROJECT_DIR, submit from the repository root" >&2; exit 1; }
source "$CI_PROJECT_DIR/env.sh"

work="$CI_PROJECT_DIR/work/build-hw"
mkdir -p "$work"
cd "$work"
bash "$CI_PROJECT_DIR/ci/hw-build.sh"
