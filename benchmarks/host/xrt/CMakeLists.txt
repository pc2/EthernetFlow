cmake_minimum_required(VERSION 3.14)
project(ethernet_flow_benchmark_host CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)
if(NOT DEFINED ETHERNET_FLOW_DIR)
    get_filename_component(ETHERNET_FLOW_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../.." ABSOLUTE)
endif()
list(APPEND CMAKE_MODULE_PATH "${CMAKE_CURRENT_SOURCE_DIR}/cmake")
include(FetchCxxopts)
if(NOT TARGET EthernetFlow::host)
    add_subdirectory("${ETHERNET_FLOW_DIR}/host/cpp/xrt" "${CMAKE_BINARY_DIR}/ethernet-flow-host")
endif()

find_package(MPI REQUIRED)

if(DEFINED ENV{XILINX_XRT})
    set(XRT_ROOT $ENV{XILINX_XRT})
else()
    message(WARNING "XILINX_XRT not set. Host build may fail.")
endif()
find_library(XRT_COREUTIL_LIB xrt_coreutil HINTS ${XRT_ROOT}/lib)
find_path(XRT_INCLUDE_DIR xrt/xrt_device.h HINTS ${XRT_ROOT}/include)

add_executable(host_ethernet_flow_test main.cpp)
target_include_directories(host_ethernet_flow_test PRIVATE
    ${XRT_INCLUDE_DIR}
    ${CMAKE_CURRENT_SOURCE_DIR}
    ${ETHERNET_FLOW_DIR}/benchmarks/kernels
)
target_link_libraries(host_ethernet_flow_test PRIVATE
    MPI::MPI_CXX
    ${XRT_COREUTIL_LIB}
    EthernetFlow::host
    cxxopts
    uuid
)
target_compile_options(host_ethernet_flow_test PRIVATE -Wall -g)
set_target_properties(host_ethernet_flow_test PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}")
add_custom_target(host DEPENDS host_ethernet_flow_test)

