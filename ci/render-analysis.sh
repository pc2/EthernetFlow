set -euo pipefail

cd "${CI_PROJECT_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
if [[ -z ${SLURM_JOB_ID:-} ]]; then
    mkdir -p work/analysis/tmp
    export TMPDIR="$PWD/work/analysis/tmp" TMP="$PWD/work/analysis/tmp" TEMP="$PWD/work/analysis/tmp"
fi
export XDG_CACHE_HOME="$PWD/work/analysis/cache"
export XDG_DATA_HOME="$PWD/work/analysis/data"
export XDG_CONFIG_HOME="$PWD/work/analysis/config"
export QUARTO_USER_DATA_PATH="$PWD/work/analysis/quarto"
mkdir -p work/analysis/runtime
export XDG_RUNTIME_DIR="$PWD/work/analysis/runtime"
trap 'quarto call julia stop >/dev/null 2>&1 || quarto call julia kill >/dev/null 2>&1 || true' EXIT

ml devel/quarto/1.8.26
ml lang/JuliaHPC/1.12.6-foss-2025a
export HPC_CI_STORAGE_DIR="${HPC_CI_STORAGE_DIR:-/scratch/hpc-prf-devccl/router/ethernet/storage}"
export HPC_CI_PACKAGE_NAME="${HPC_CI_PACKAGE_NAME:-ethernet-flow}"
export HPC_CI_PACKAGE_VERSION="${HPC_CI_PACKAGE_VERSION:-1.0.0}"
# The depot keeps the compiled packages between pipelines, a colon separated list reads from further depots.
analysis_cache=${ETHERNET_FLOW_ANALYSIS_CACHE:-"$HPC_CI_STORAGE_DIR/$HPC_CI_PACKAGE_NAME/$HPC_CI_PACKAGE_VERSION"}
export ETHERNET_FLOW_JULIA_DEPOT="${ETHERNET_FLOW_JULIA_DEPOT:-$analysis_cache/julia-depot}"
mkdir -p "${ETHERNET_FLOW_JULIA_DEPOT%%:*}"
export JULIA_DEPOT_PATH="$ETHERNET_FLOW_JULIA_DEPOT"
export JULIA_NUM_THREADS=2
export JULIA_NUM_PRECOMPILE_TASKS=2
export QUARTO_JULIA_PROJECT="$PWD/analysis"
export ETHERNET_FLOW_RESULTS_FILE="${ETHERNET_FLOW_RESULTS_FILE:-${HPC_CI_RESULTS_FILE:-$PWD/collected/hpc-ci-results.json}}"
# The uv cache keeps the report parser and its Python between pipelines.
export UV_CACHE_DIR="${ETHERNET_FLOW_UV_CACHE:-$analysis_cache/uv-cache}"
export UV_PYTHON_INSTALL_DIR="$UV_CACHE_DIR/python"

# Every collected hardware image gets the routed utilization of its compute units, XRT stays out of the Julia environment.
(ml fpga xilinx/xrt/2.16 && python3 ci/collect-resources.py "$ETHERNET_FLOW_RESULTS_FILE")

julia --startup-file=no --project=analysis -e 'using Pkg; Pkg.instantiate()'
julia --startup-file=no --project=analysis analysis/test_results.jl
julia --startup-file=no --project=analysis analysis/test_dcmac.jl
quarto render analysis
test -s analysis/_book/index.html
