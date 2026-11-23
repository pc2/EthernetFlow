set -euo pipefail
cmake -S "$CI_PROJECT_DIR/test" -B . -DBUILD_TARGET=sw_emu -DFPGA_PLATFORM="$ETHERNET_FLOW_PLATFORM" 2>&1 | tee configure.log
cmake --build . --parallel 4 --target host 2>&1 | tee host-build.log
./host_ethernet_flow_test --help > /dev/null
g++ -std=c++17 -O1 -Wall -Wno-unused-label -I"$XILINX_HLS/include" -I"$CI_PROJECT_DIR/include" \
  -I"$CI_PROJECT_DIR/test/hls" -o kernel-csim "$CI_PROJECT_DIR/test/hls/tb_kernels.cpp" "$CI_PROJECT_DIR/test/hls/eth_send.cpp" \
  "$CI_PROJECT_DIR/test/hls/eth_recv.cpp" 2>&1 | tee kernel-csim.log
./kernel-csim 2>&1 | tee -a kernel-csim.log
g++ -std=c++17 -O1 -Wall -Wno-unused-label -I"$XILINX_HLS/include" -I"$CI_PROJECT_DIR/include" \
  -o frame-csim "$CI_PROJECT_DIR/test/hls/tb_frame.cpp" 2>&1 | tee frame-csim.log
./frame-csim 2>&1 | tee -a frame-csim.log
# The emulation sources compile natively, the switch as a program and the pipe kernel against the HLS headers.
make -C "$CI_PROJECT_DIR" ethernet_switch BUILD_DIR="$PWD/ethernet-flow" 2>&1 | tee switch.log
./ethernet-flow/ethernet_switch --help > /dev/null
g++ -std=c++17 -fsyntax-only -Wall -Wno-unused-label -Wno-unknown-pragmas -I"$XILINX_HLS/include" \
  -I"$CI_PROJECT_DIR/include" "$CI_PROJECT_DIR/hls/ethernet_flow_sw_emu.cpp" 2>&1 | tee sw-emu-kernel.log
# The dry runs check the library Makefile and its Make fragment without Vivado.
# Make runs recursive make lines even in a dry run, MAKE=true keeps the fragment from entering the library.
make -C "$CI_PROJECT_DIR" -n ethernet_hw ethernet_hw_emu ethernet_sw_emu BUILD_DIR="$PWD/ethernet-flow" 2>&1 | tee library.log
make -n -f "$CI_PROJECT_DIR/ethernet_flow.mk" ETHERNET_FLOW_DIR="$CI_PROJECT_DIR" ethernet_flow_hw MAKE=true 2>&1 | tee -a library.log
# The testbenches run in xsim from the job directory, the define file comes from the build directory.
make -f "$CI_PROJECT_DIR/Makefile" BUILD_DIR="$PWD/ethernet-flow" \
  run_control_s_axi_tb run_padding_tb run_pause_tb run_filter_tb run_tx_guard_tb run_register_slice_tb run_link_tb run_drp_tb run_hw_emu_tb 2>&1 | tee testbench.log
# xsim exits with status zero after $fatal, so the log decides, each of the nine testbenches prints one PASS line.
if grep -q '^Fatal:' testbench.log || [[ "$(grep -c '^PASS: ' testbench.log)" -ne 9 ]]; then
  echo "a testbench failed, see testbench.log" >&2
  exit 1
fi
# bash -n checks only its first file, so every script gets its own call.
for script in "$CI_PROJECT_DIR"/ci/*.sh "$CI_PROJECT_DIR"/tools/topomux "$CI_PROJECT_DIR"/test/scripts/*.sh \
  "$CI_PROJECT_DIR"/test/scripts/slurm/*.sh; do
  bash -n "$script"
done
python3 "$CI_PROJECT_DIR/ci/check_matrix.py" "$CI_PROJECT_DIR/ci/matrix" 2>&1 | tee matrix.log
python3 "$CI_PROJECT_DIR/ci/test_collect_resources.py" 2>&1 | tee resources.log
