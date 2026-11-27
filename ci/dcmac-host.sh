set -euo pipefail
export CARGO_TARGET_DIR="$PWD/host-target"
export CARGO_HOME="$PWD/cargo-home"
rustc --version > host-toolchain.log
cargo --version >> host-toolchain.log
bash "$CI_PROJECT_DIR/benchmarks/host/tapasco/build.sh" "$TAPASCO_HOME/runtime/libtapasco" 2>&1 | tee host-build.log
mkdir bin
cp "$CARGO_TARGET_DIR/debug/ethernetflow-ctl" "$CARGO_TARGET_DIR/debug/ethernetflow-bench" bin/
ldd bin/ethernetflow-bench > host-libraries.log
python3 "$CI_PROJECT_DIR/ci/check_matrix.py" "$CI_PROJECT_DIR/ci/matrix" 2>&1 | tee matrix.log
bash "$CI_PROJECT_DIR/tests/integrations/tapasco/check_sweep.sh" "$PWD/failure-checks" 2>&1 | tee sweep-check.log
export ETHERNETFLOW_BENCH="$PWD/bin/ethernetflow-bench" ETHERNETFLOW_CTL="$PWD/bin/ethernetflow-ctl"
for profile in functional performance continuous; do
    SWEEP_FECS=rs544 SWEEP_PAUSES=3 SWEEP_GROUPS="$profile" \
        bash "$CI_PROJECT_DIR/benchmarks/host/tapasco/run_sweep.sh" 0 "$PWD/dry-run-$profile" --dry-run >> dry-run.log 2>&1
done
