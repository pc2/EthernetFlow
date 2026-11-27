set -euo pipefail
vivado -version > toolchain.log
grep -Eqi "^Vivado v${TOOLCHAIN//./\\.}([ .]|$)" toolchain.log
bash "$CI_PROJECT_DIR/integrations/tapasco/prepare_toolflow.sh" "$TAPASCO_HOME" "$PWD/tapasco"
make -f "$CI_PROJECT_DIR/Makefile" BUILD_DIR="$PWD/rtl-build" STREAM_TEST_WIDTH=1024 \
    run_control_s_axi_tb run_padding_tb run_filter_tb run_tx_guard_tb run_register_slice_tb run_io_tb \
    run_dcmac_tb run_dcmac_pause_tb run_dcmac_io_tb run_dcmac_port_tb 2>&1 | tee testbench.log
if grep -q '^Fatal:' testbench.log || [[ $(grep -c '^PASS: ' testbench.log) != 11 ]]; then
    echo "A testbench failed, inspect testbench.log." >&2
    exit 1
fi
vivado -mode batch -source "$CI_PROJECT_DIR/tests/integrations/tapasco/check_bd.tcl" \
    -tclargs "$PWD/tapasco/toolflow/vivado" "$PWD/bd-check" 4 2>&1 | tee block-design.log
if grep -q '^ERROR:' block-design.log; then exit 1; fi
grep -q '^PASS: EthernetFlow DCMAC block design with 4 ports' block-design.log
