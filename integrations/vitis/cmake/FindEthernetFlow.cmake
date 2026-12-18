#
# Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
# SPDX-License-Identifier: MIT
#
# FindEthernetFlow.cmake -- CMake integration for the EthernetFlow FPGA library.
#
# Usage:
#
#   set(ETHERNET_FLOW_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../EthernetFlow")
#   list(APPEND CMAKE_MODULE_PATH "${ETHERNET_FLOW_DIR}/cmake")
#   find_package(EthernetFlow REQUIRED)
#
#   target_link_libraries(my_host PRIVATE EthernetFlow::host)
#   ethernet_flow_build_hw()       # adds custom target producing $(ETHERNET_FLOW_XOS_HW)
#   ethernet_flow_build_hw_emu()
#   ethernet_flow_build_sw_emu()
#   ethernet_flow_build_switch()
#
# Provides:
#   EthernetFlow::host           - INTERFACE target exposing the host-side header
#   ETHERNET_FLOW_INCLUDE_DIR    - include directory of the host API and the frame helpers of HLS kernels
#   ETHERNET_FLOW_FRAME_HEADER   - path of EthernetFlowFrame.hpp as a dependency of the kernel builds
#   ETHERNET_FLOW_XOS_HW         - list of hw .xo paths
#   ETHERNET_FLOW_XOS_HW_EMU     - list of hw_emu .xo paths
#   ETHERNET_FLOW_XO_SW_EMU      - sw_emu .xo path
#   ETHERNET_FLOW_SWITCH         - path of the software switch binary
#   ETHERNET_FLOW_TOPOMUX        - pinned topomux launcher that lays out emulated and hardware links
#   ETHERNET_FLOW_DPI_SRC        - DPI-C source path (pass to v++ --vivado.prop for hw_emu)
#
# Notes:
# The build functions delegate dependency checks and generation to the Vitis Makefile.
#

if(NOT DEFINED ETHERNET_FLOW_DIR)
    # Resolve the source root from this integration.
    get_filename_component(ETHERNET_FLOW_DIR "${CMAKE_CURRENT_LIST_DIR}/../../.." ABSOLUTE)
endif()

# Every consumer builds the kernels in its own build tree, so two applications with different parameters never share them.
set(ETHERNET_FLOW_BUILD_DIR "${CMAKE_BINARY_DIR}/ethernet-flow"
    CACHE PATH "EthernetFlow kernel build directory")

find_path(ETHERNET_FLOW_INCLUDE_DIR
    NAMES EthernetFlowFrame.hpp
    PATHS "${ETHERNET_FLOW_DIR}/include"
    NO_DEFAULT_PATH
)

set(ETHERNET_FLOW_FRAME_HEADER "${ETHERNET_FLOW_INCLUDE_DIR}/EthernetFlowFrame.hpp")

set(ETHERNET_FLOW_XOS_HW
    "${ETHERNET_FLOW_BUILD_DIR}/ethernet_flow_hw_0.xo"
    "${ETHERNET_FLOW_BUILD_DIR}/ethernet_flow_hw_1.xo"
)
set(ETHERNET_FLOW_XOS_HW_EMU
    "${ETHERNET_FLOW_BUILD_DIR}/ethernet_flow_hw_emu_0.xo"
    "${ETHERNET_FLOW_BUILD_DIR}/ethernet_flow_hw_emu_1.xo"
)
set(ETHERNET_FLOW_XO_SW_EMU "${ETHERNET_FLOW_BUILD_DIR}/ethernet_flow_sw_emu.xo")
set(ETHERNET_FLOW_SWITCH    "${ETHERNET_FLOW_BUILD_DIR}/ethernet_switch")
set(ETHERNET_FLOW_TOPOMUX   "${ETHERNET_FLOW_DIR}/tools/topomux")
set(ETHERNET_FLOW_DPI_SRC   "${ETHERNET_FLOW_DIR}/rtl/mac/stub/ethernet_flow_dpi.c")

if(NOT TARGET EthernetFlow::host)
    add_subdirectory("${ETHERNET_FLOW_DIR}/host/cpp/xrt" "${CMAKE_BINARY_DIR}/ethernet-flow-host")
endif()

# Forward ETHERNET_FLOW_<VAR> into <VAR>=value on the Makefile invocation.
set(_ETHERNET_FLOW_MAKE_ARGS BUILD_DIR=${ETHERNET_FLOW_BUILD_DIR})
# The board file sets the part, the MAC sites, the transceivers and the clocks, so they are no application parameters.
foreach(var BOARD PLATFORM FEC MAX_FRAME PAUSE_PRIORITY RX_FILTER RX_FILTER_GROUPS
            RX_FIFO_SIZE TX_FIFO_SIZE PAUSE_QUANTA PAUSE_REFRESH RX_FIFO_PROG_FULL RX_FIFO_PROG_EMPTY
            OWN_ADDRESS_0 OWN_ADDRESS_1)
    if(DEFINED ETHERNET_FLOW_${var})
        list(APPEND _ETHERNET_FLOW_MAKE_ARGS "${var}=${ETHERNET_FLOW_${var}}")
    endif()
endforeach()

find_program(_ETHERNET_FLOW_MAKE NAMES gmake make)
if(NOT _ETHERNET_FLOW_MAKE)
    message(FATAL_ERROR "EthernetFlow kernel builds require GNU Make.")
endif()
mark_as_advanced(_ETHERNET_FLOW_MAKE)
if(CMAKE_VERSION VERSION_GREATER_EQUAL 3.28)
    set(_ETHERNET_FLOW_JOB_SERVER JOB_SERVER_AWARE TRUE)
endif()

# Make owns the source dependencies and checks parameter changes on every invocation.
function(_ethernet_flow_build target make_target)
    if(NOT TARGET ${target})
        add_custom_target(${target}
            COMMAND ${_ETHERNET_FLOW_MAKE} -f ${ETHERNET_FLOW_DIR}/integrations/vitis/Makefile
                    ${make_target} ${_ETHERNET_FLOW_MAKE_ARGS}
            BYPRODUCTS ${ARGN}
            ${_ETHERNET_FLOW_JOB_SERVER}
            COMMENT "Checking EthernetFlow ${make_target} outputs"
            VERBATIM
        )
    endif()
endfunction()

function(ethernet_flow_build_hw)
    _ethernet_flow_build(ethernet_flow_hw_kernels ethernet_hw ${ETHERNET_FLOW_XOS_HW})
endfunction()

function(ethernet_flow_build_hw_emu)
    _ethernet_flow_build(ethernet_flow_hw_emu_kernels ethernet_hw_emu ${ETHERNET_FLOW_XOS_HW_EMU})
endfunction()

function(ethernet_flow_build_sw_emu)
    _ethernet_flow_build(ethernet_flow_sw_emu_kernel ethernet_sw_emu ${ETHERNET_FLOW_XO_SW_EMU})
endfunction()

function(ethernet_flow_build_switch)
    _ethernet_flow_build(ethernet_flow_switch ethernet_switch ${ETHERNET_FLOW_SWITCH})
endfunction()

include(FindPackageHandleStandardArgs)
find_package_handle_standard_args(EthernetFlow
    REQUIRED_VARS ETHERNET_FLOW_INCLUDE_DIR ETHERNET_FLOW_DIR
)
