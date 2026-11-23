cmake_minimum_required(VERSION 3.14)
project(ethernet_flow_test CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)

set(BUILD_TARGET "hw" CACHE STRING "Build target (hw, hw_emu, sw_emu)")
if(NOT BUILD_TARGET MATCHES "^(hw|hw_emu|sw_emu)$")
    message(FATAL_ERROR "BUILD_TARGET must be hw, hw_emu or sw_emu")
endif()
set(FPGA_PLATFORM "xilinx_u280_gen3x16_xdma_1_202211_1" CACHE STRING "FPGA platform")

# The library packages the EthernetFlow kernels into the build tree and provides the host header.
if(NOT DEFINED ETHERNET_FLOW_DIR)
    get_filename_component(ETHERNET_FLOW_DIR "${CMAKE_CURRENT_SOURCE_DIR}/.." ABSOLUTE)
endif()
set(ETHERNET_FLOW_BUILD_DIR "${CMAKE_BINARY_DIR}/ethernet-flow" CACHE PATH "EthernetFlow kernel build directory")
set(ETHERNET_FLOW_PLATFORM "${FPGA_PLATFORM}")
list(APPEND CMAKE_MODULE_PATH "${ETHERNET_FLOW_DIR}/cmake" "${CMAKE_CURRENT_SOURCE_DIR}/cmake")
find_package(EthernetFlow REQUIRED)
include(FetchCxxopts)

message(STATUS "EthernetFlow test configuration:")
message(STATUS "  BUILD_TARGET:      ${BUILD_TARGET}")
message(STATUS "  FPGA_PLATFORM:     ${FPGA_PLATFORM}")
message(STATUS "  ETHERNET_FLOW_DIR: ${ETHERNET_FLOW_DIR}")

find_package(MPI REQUIRED)

if(DEFINED ENV{XILINX_XRT})
    set(XRT_ROOT $ENV{XILINX_XRT})
else()
    message(WARNING "XILINX_XRT not set. Host build may fail.")
endif()
find_library(XRT_COREUTIL_LIB xrt_coreutil HINTS ${XRT_ROOT}/lib)
find_path(XRT_INCLUDE_DIR xrt/xrt_device.h HINTS ${XRT_ROOT}/include)

add_executable(host_ethernet_flow_test host/main.cpp)
target_include_directories(host_ethernet_flow_test PRIVATE
    ${XRT_INCLUDE_DIR}
    ${CMAKE_CURRENT_SOURCE_DIR}/host
    ${CMAKE_CURRENT_SOURCE_DIR}/hls
)
target_link_libraries(host_ethernet_flow_test PRIVATE
    MPI::MPI_CXX
    ${XRT_COREUTIL_LIB}
    EthernetFlow::host
    cxxopts
    uuid
)
target_compile_options(host_ethernet_flow_test PRIVATE -Wall -g)
add_custom_target(host DEPENDS host_ethernet_flow_test)

set(KERNEL_HEADERS ${CMAKE_CURRENT_SOURCE_DIR}/hls/common.hpp ${CMAKE_CURRENT_SOURCE_DIR}/hls/protocol.hpp
    ${ETHERNET_FLOW_FRAME_HEADER})

function(add_hls_kernel name target)
    set(xo "${CMAKE_BINARY_DIR}/${name}_${target}.xo")
    add_custom_command(
        OUTPUT ${xo}
        COMMAND v++ --compile --platform ${FPGA_PLATFORM} --target ${target} --save-temps
                -I${ETHERNET_FLOW_INCLUDE_DIR} -I${CMAKE_CURRENT_SOURCE_DIR}/hls
                --temp_dir ${CMAKE_BINARY_DIR}/_x_${name}_${target}
                --kernel ${name}
                --output ${xo}
                ${CMAKE_CURRENT_SOURCE_DIR}/hls/${name}.cpp
        DEPENDS ${CMAKE_CURRENT_SOURCE_DIR}/hls/${name}.cpp ${KERNEL_HEADERS}
        WORKING_DIRECTORY ${CMAKE_BINARY_DIR}
        COMMENT "Compiling ${name} kernel (${target})"
        VERBATIM
    )
    add_custom_target(${name}_${target}_xo DEPENDS ${xo})
endfunction()

# The MACs of both QSFP ports come from the library in the flavour of the build target.
if(BUILD_TARGET STREQUAL "hw")
    ethernet_flow_build_hw()
    set(MAC_XO ${ETHERNET_FLOW_XOS_HW})
    set(MAC_KERNELS ethernet_flow_hw_kernels)
    # The link configuration sets the implementation strategy and reports the submodules, the timing and the clock domain crossings of the EthernetFlow cores after routing.
    set(LINK_CONFIG_FILE "${CMAKE_BINARY_DIR}/link.cfg")
    set(LINK_HOOKS ${CMAKE_CURRENT_SOURCE_DIR}/tcl/report_cores.tcl)
    file(WRITE ${LINK_CONFIG_FILE}
"[vivado]
prop=run.impl_1.strategy=Performance_NetDelay_low
prop=run.impl_1.STEPS.ROUTE_DESIGN.TCL.POST=${LINK_HOOKS}
")
    set(LINK_OPTIONS --optimize 3 --config ${CMAKE_CURRENT_SOURCE_DIR}/cfg/ethernet_flow_test_hw.cfg --config ${LINK_CONFIG_FILE})
elseif(BUILD_TARGET STREQUAL "hw_emu")
    ethernet_flow_build_hw_emu()
    set(MAC_XO ${ETHERNET_FLOW_XOS_HW_EMU})
    set(MAC_KERNELS ethernet_flow_hw_emu_kernels)
    # The simulation compiles the DPI side of the MAC stub.
    set(LINK_OPTIONS --config ${CMAKE_CURRENT_SOURCE_DIR}/cfg/ethernet_flow_test_hw_emu.cfg
        --vivado.prop "fileset.sim_1.{xsim.compile.xsc.more_options}={${ETHERNET_FLOW_DPI_SRC}}")
else()
    ethernet_flow_build_sw_emu()
    set(MAC_XO ${ETHERNET_FLOW_XO_SW_EMU})
    set(MAC_KERNELS ethernet_flow_sw_emu_kernel)
    set(LINK_OPTIONS --config ${CMAKE_CURRENT_SOURCE_DIR}/cfg/ethernet_flow_test_sw_emu.cfg)
endif()
add_custom_target(ethernet_flow DEPENDS ${MAC_KERNELS})

add_hls_kernel(eth_send ${BUILD_TARGET})
add_hls_kernel(eth_recv ${BUILD_TARGET})
set(ETH_SEND_XO "${CMAKE_BINARY_DIR}/eth_send_${BUILD_TARGET}.xo")
set(ETH_RECV_XO "${CMAKE_BINARY_DIR}/eth_recv_${BUILD_TARGET}.xo")
add_custom_target(kernels DEPENDS eth_send_${BUILD_TARGET}_xo eth_recv_${BUILD_TARGET}_xo)

set(XCLBIN "${CMAKE_BINARY_DIR}/ethernet_flow_test_${BUILD_TARGET}.xclbin")
add_custom_command(
    OUTPUT ${XCLBIN}
    COMMAND v++ --link --platform ${FPGA_PLATFORM} --target ${BUILD_TARGET} --save-temps
            --temp_dir ${CMAKE_BINARY_DIR}/_x_link
            ${LINK_OPTIONS}
            --output ${XCLBIN}
            ${MAC_XO} ${ETH_SEND_XO} ${ETH_RECV_XO}
    DEPENDS ${MAC_XO} ${ETH_SEND_XO} ${ETH_RECV_XO} ${LINK_HOOKS}
            ${CMAKE_CURRENT_SOURCE_DIR}/cfg/ethernet_flow_test_${BUILD_TARGET}.cfg
    WORKING_DIRECTORY ${CMAKE_BINARY_DIR}
    COMMENT "Linking ethernet_flow_test_${BUILD_TARGET}.xclbin"
    VERBATIM
)
add_custom_target(xclbin DEPENDS ${XCLBIN})

# Emulation needs the device description and the software switch next to the image.
if(NOT BUILD_TARGET STREQUAL "hw")
    set(EMCONFIG_JSON "${CMAKE_BINARY_DIR}/emconfig.json")
    add_custom_command(
        OUTPUT ${EMCONFIG_JSON}
        COMMAND emconfigutil --platform ${FPGA_PLATFORM} --od ${CMAKE_BINARY_DIR}
        COMMENT "Generating emconfig.json"
        VERBATIM
    )
    add_custom_target(emconfig DEPENDS ${EMCONFIG_JSON})
endif()
ethernet_flow_build_switch()
add_custom_target(switch DEPENDS ethernet_flow_switch)
