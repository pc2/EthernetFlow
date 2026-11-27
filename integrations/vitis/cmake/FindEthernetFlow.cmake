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
#   Vivado and v++ are not driven natively by CMake. The ethernet_flow_build_*
#   functions wrap add_custom_command invocations of the library Makefile.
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
            RX_FIFO_SIZE TX_FIFO_SIZE PAUSE_QUANTA PAUSE_REFRESH RX_FIFO_PROG_FULL RX_FIFO_PROG_EMPTY)
    if(DEFINED ETHERNET_FLOW_${var})
        list(APPEND _ETHERNET_FLOW_MAKE_ARGS "${var}=${ETHERNET_FLOW_${var}}")
    endif()
endforeach()

if(NOT DEFINED ETHERNET_FLOW_BOARD)
    set(ETHERNET_FLOW_BOARD u280)
endif()
set(_ETHERNET_FLOW_RTL
    ${ETHERNET_FLOW_DIR}/integrations/vitis/rtl/ethernet_flow.v.template.v
    ${ETHERNET_FLOW_DIR}/rtl/core/ethernet_flow_control_s_axi.v
    ${ETHERNET_FLOW_DIR}/rtl/core/ethernet_flow_configuration.v
    ${ETHERNET_FLOW_DIR}/rtl/core/ethernet_flow_drp.v
    ${ETHERNET_FLOW_DIR}/rtl/core/ethernet_flow_filter.v
    ${ETHERNET_FLOW_DIR}/rtl/core/ethernet_flow_io.v
    ${ETHERNET_FLOW_DIR}/rtl/core/ethernet_flow_monitor.v
    ${ETHERNET_FLOW_DIR}/rtl/core/ethernet_flow_padding.v
    ${ETHERNET_FLOW_DIR}/rtl/core/ethernet_flow_pause.v
    ${ETHERNET_FLOW_DIR}/rtl/core/ethernet_flow_register_slice.v
    ${ETHERNET_FLOW_DIR}/rtl/core/ethernet_flow_sync_bus.v
    ${ETHERNET_FLOW_DIR}/rtl/core/ethernet_flow_tx_guard.v
    ${ETHERNET_FLOW_DIR}/rtl/mac/cmac_usplus/ethernet_flow_link.v
)

function(ethernet_flow_build_hw)
    add_custom_command(
        OUTPUT ${ETHERNET_FLOW_XOS_HW}
        COMMAND $(MAKE) -C ${ETHERNET_FLOW_DIR} ethernet_hw ${_ETHERNET_FLOW_MAKE_ARGS}
        DEPENDS
            ${ETHERNET_FLOW_DIR}/Makefile
            ${ETHERNET_FLOW_DIR}/integrations/vitis/Makefile
            ${ETHERNET_FLOW_DIR}/cmake/FindEthernetFlow.cmake
            ${_ETHERNET_FLOW_RTL}
            ${ETHERNET_FLOW_DIR}/rtl/mac/cmac_usplus/ethernet_flow_reset.v
            ${ETHERNET_FLOW_DIR}/integrations/vitis/tcl/pack_kernel.tcl
            ${ETHERNET_FLOW_DIR}/integrations/vitis/tcl/create_cmac_ip.tcl
            ${ETHERNET_FLOW_DIR}/boards/${ETHERNET_FLOW_BOARD}/board.mk
            ${ETHERNET_FLOW_DIR}/boards/${ETHERNET_FLOW_BOARD}/cmac_usplus_0.xdc
            ${ETHERNET_FLOW_DIR}/boards/${ETHERNET_FLOW_BOARD}/cmac_usplus_1.xdc
        COMMENT "Building EthernetFlow hw kernels"
        VERBATIM
    )
    if(NOT TARGET ethernet_flow_hw_kernels)
        add_custom_target(ethernet_flow_hw_kernels DEPENDS ${ETHERNET_FLOW_XOS_HW})
    endif()
endfunction()

function(ethernet_flow_build_hw_emu)
    add_custom_command(
        OUTPUT ${ETHERNET_FLOW_XOS_HW_EMU}
        COMMAND $(MAKE) -C ${ETHERNET_FLOW_DIR} ethernet_hw_emu ${_ETHERNET_FLOW_MAKE_ARGS}
        DEPENDS
            ${ETHERNET_FLOW_DIR}/Makefile
            ${ETHERNET_FLOW_DIR}/integrations/vitis/Makefile
            ${ETHERNET_FLOW_DIR}/cmake/FindEthernetFlow.cmake
            ${_ETHERNET_FLOW_RTL}
            ${ETHERNET_FLOW_DIR}/rtl/mac/stub/ethernet_flow_cmac_stub.sv
            ${ETHERNET_FLOW_DIR}/rtl/mac/stub/ethernet_flow_dpi.c
            ${ETHERNET_FLOW_DIR}/integrations/vitis/tcl/pack_kernel.tcl
        COMMENT "Building EthernetFlow hw_emu kernels"
        VERBATIM
    )
    if(NOT TARGET ethernet_flow_hw_emu_kernels)
        add_custom_target(ethernet_flow_hw_emu_kernels DEPENDS ${ETHERNET_FLOW_XOS_HW_EMU})
    endif()
endfunction()

function(ethernet_flow_build_sw_emu)
    add_custom_command(
        OUTPUT ${ETHERNET_FLOW_XO_SW_EMU}
        COMMAND $(MAKE) -C ${ETHERNET_FLOW_DIR} ethernet_sw_emu ${_ETHERNET_FLOW_MAKE_ARGS}
        DEPENDS
            ${ETHERNET_FLOW_DIR}/Makefile
            ${ETHERNET_FLOW_DIR}/integrations/vitis/Makefile
            ${ETHERNET_FLOW_DIR}/integrations/vitis/hls/ethernet_flow_sw_emu.cpp
            ${ETHERNET_FLOW_DIR}/include/ethernet_flow_pipe.h
        COMMENT "Building EthernetFlow sw_emu kernel"
        VERBATIM
    )
    if(NOT TARGET ethernet_flow_sw_emu_kernel)
        add_custom_target(ethernet_flow_sw_emu_kernel DEPENDS ${ETHERNET_FLOW_XO_SW_EMU})
    endif()
endfunction()

function(ethernet_flow_build_switch)
    add_custom_command(
        OUTPUT ${ETHERNET_FLOW_SWITCH}
        COMMAND $(MAKE) -C ${ETHERNET_FLOW_DIR} ethernet_switch ${_ETHERNET_FLOW_MAKE_ARGS}
        DEPENDS
            ${ETHERNET_FLOW_DIR}/Makefile
            ${ETHERNET_FLOW_DIR}/integrations/vitis/Makefile
            ${ETHERNET_FLOW_DIR}/tools/ethernet_switch/switch.c
            ${ETHERNET_FLOW_DIR}/include/ethernet_flow_pipe.h
        COMMENT "Building EthernetFlow software switch"
        VERBATIM
    )
    if(NOT TARGET ethernet_flow_switch)
        add_custom_target(ethernet_flow_switch DEPENDS ${ETHERNET_FLOW_SWITCH})
    endif()
endfunction()

include(FindPackageHandleStandardArgs)
find_package_handle_standard_args(EthernetFlow
    REQUIRED_VARS ETHERNET_FLOW_INCLUDE_DIR ETHERNET_FLOW_DIR
)
