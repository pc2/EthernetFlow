set -euo pipefail

cd "${CI_PROJECT_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
mkdir -p work/analysis/tmp
export TMPDIR="$PWD/work/analysis/tmp" TMP="$PWD/work/analysis/tmp" TEMP="$PWD/work/analysis/tmp"
export XDG_CACHE_HOME="$PWD/work/analysis/cache"
export XDG_DATA_HOME="$PWD/work/analysis/data"
export XDG_CONFIG_HOME="$PWD/work/analysis/config"
export QUARTO_USER_DATA_PATH="$PWD/work/analysis/quarto"

ml devel/quarto/1.8.26
ml lang/JuliaHPC/1.12.6-foss-2025a
export HPC_CI_STORAGE_DIR="${HPC_CI_STORAGE_DIR:-/scratch/pc2-mitarbeiter/fpga-ci-storage/ethernet-flow}"
export HPC_CI_PACKAGE_NAME="${HPC_CI_PACKAGE_NAME:-ethernet-flow}"
export HPC_CI_PACKAGE_VERSION="${HPC_CI_PACKAGE_VERSION:-1.0.0}"
# The depot keeps the compiled packages between pipelines, a colon separated list reads from further depots.
export ETHERNET_FLOW_JULIA_DEPOT="${ETHERNET_FLOW_JULIA_DEPOT:-$HPC_CI_STORAGE_DIR/$HPC_CI_PACKAGE_NAME/$HPC_CI_PACKAGE_VERSION/julia-depot}"
mkdir -p "${ETHERNET_FLOW_JULIA_DEPOT%%:*}"
export JULIA_DEPOT_PATH="$ETHERNET_FLOW_JULIA_DEPOT"
export JULIA_NUM_THREADS=2
export JULIA_NUM_PRECOMPILE_TASKS=2
export QUARTO_JULIA_PROJECT="$PWD/analysis"
export ETHERNET_FLOW_RESULTS_FILE="${ETHERNET_FLOW_RESULTS_FILE:-${HPC_CI_RESULTS_FILE:-$PWD/collected/hpc-ci-results.json}}"

julia --startup-file=no --project=analysis -e 'using Pkg; Pkg.instantiate()'
julia --startup-file=no --project=analysis analysis/test_results.jl
quarto render analysis
test -s analysis/_book/index.html
