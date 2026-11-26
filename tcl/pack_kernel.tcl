#
# Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
# SPDX-License-Identifier: MIT
#

# Packages one EthernetFlow kernel instance as a Vitis RTL kernel.
# Arguments: <hw|hw_emu> <part> <instance> <source dir> <build dir> <board>
# The hw kernel wraps the CMAC IP with its transceiver ports, the hw_emu kernel wraps the DPI-C pipe stub without transceivers.
lassign $argv target part instance src_dir build_dir board

# Adds an interface to the core and maps its logical ports to physical ports.
proc add_interface {core name mode bus abstraction ports} {
    ipx::add_bus_interface ${name} ${core}
    set interface [ipx::get_bus_interfaces ${name} -of_objects ${core}]
    set_property interface_mode ${mode} ${interface}
    set_property abstraction_type_vlnv ${abstraction} ${interface}
    set_property bus_type_vlnv ${bus} ${interface}
    foreach {logical physical} ${ports} {
        ipx::add_port_map ${logical} ${interface}
        set_property physical_name ${physical} [ipx::get_port_maps ${logical} -of_objects ${interface}]
    }
}

set kernel ethernet_flow_${instance}
set ip_dir [file normalize ./ethernet_flow_ip_${instance}]
set staged_dir ${ip_dir}/src

# The generated sources are staged inside the IP directory, so the packaged include file keeps a relative path.
set generated_top ${build_dir}/rtl/ethernet_flow_${instance}.v
if {$target eq "hw_emu"} {
    set generated_top ${build_dir}/rtl/hw_emu/ethernet_flow_${instance}.v
}
file mkdir ${staged_dir}
file copy -force ${build_dir}/rtl/${target}/ethernet_flow_define.v ${staged_dir}/ethernet_flow_define.v
file copy -force ${generated_top} ${staged_dir}/${kernel}.v

set sources [list ${staged_dir}/ethernet_flow_define.v ${staged_dir}/${kernel}.v]
foreach name {application_monitor control_s_axi configuration drp filter io monitor padding pause register_slice sync_bus tx_guard} {
    lappend sources ${src_dir}/rtl/core/ethernet_flow_${name}.v
}
lappend sources ${src_dir}/rtl/mac/cmac_usplus/ethernet_flow_link.v
if {$target eq "hw"} {
    lappend sources ${src_dir}/rtl/mac/cmac_usplus/ethernet_flow_reset.v
    lappend sources ${build_dir}/ip_creation/cmac_usplus_${instance}/cmac_usplus_${instance}.xci
} else {
    lappend sources ${src_dir}/rtl/mac/stub/ethernet_flow_cmac_stub.sv
}

create_project ${kernel} ./${kernel} -part ${part}
add_files -norecurse -fileset sources_1 ${sources}
if {$target eq "hw"} {
    add_files -norecurse -fileset constrs_1 ${src_dir}/boards/${board}/cmac_usplus_${instance}.xdc
}
set_property file_type {Verilog Header} [get_files ${staged_dir}/ethernet_flow_define.v]
set_property include_dirs [list ${staged_dir}] [get_filesets sources_1]
set_property top ${kernel} [get_filesets sources_1]
update_compile_order -fileset sources_1

ipx::package_project -root_dir ${ip_dir} -vendor xilinx.com -library user -taxonomy /UserIP -import_files -set_current true
set core [ipx::current_core]

foreach port {ap_clk ap_rst_n} {
    if {[llength [ipx::get_ports ${port} -of_objects ${core}]] != 1} {
        error "The kernel ${kernel} has no port ${port}."
    }
}
ipx::infer_bus_interface ap_clk xilinx.com:signal:clock_rtl:1.0 ${core}
ipx::infer_bus_interface ap_rst_n xilinx.com:signal:reset_rtl:1.0 ${core}
if {$target eq "hw"} {
    # The free running clock is a plain port, Vivado infers a clock interface for it.
    ipx::remove_bus_interface init_clk ${core}
}
ipx::associate_bus_interfaces -clock ap_clk -reset ap_rst_n ${core}
foreach name {s_axi_control rx_axis tx_axis} {
    ipx::associate_bus_interfaces -busif ${name} -clock ap_clk ${core}
}
# The Vitis linker takes the stream frequency from the link clock only when the packaged interface carries none.
foreach name {rx_axis tx_axis} {
    set interface [ipx::get_bus_interfaces ${name} -of_objects ${core}]
    if {[llength [ipx::get_bus_parameters FREQ_HZ -of_objects ${interface}]] != 0} {
        ipx::remove_bus_parameter FREQ_HZ ${interface}
    }
}
if {$target eq "hw"} {
    add_interface ${core} gt_port master xilinx.com:interface:gt:1.0 xilinx.com:interface:gt_rtl:1.0 \
        {GRX_P gt_rxp_in GRX_N gt_rxn_in GTX_P gt_txp_out GTX_N gt_txn_out}
    add_interface ${core} gt_refclk_${instance} slave xilinx.com:interface:diff_clock:1.0 xilinx.com:interface:diff_clock_rtl:1.0 \
        [list CLK_P gt_refclk_${instance}_p CLK_N gt_refclk_${instance}_n]
}

set_property sdx_kernel true ${core}
set_property sdx_kernel_type rtl ${core}
ipx::update_source_project_archive -component ${core}
ipx::save_core ${core}

package_xo -force \
    -xo_path ${build_dir}/ethernet_flow_${target}_${instance}.xo \
    -kernel_name ${kernel} \
    -ctrl_protocol ap_ctrl_none \
    -ip_directory ${ip_dir} \
    -output_kernel_xml ${build_dir}/ethernet_flow_${target}_${instance}.xml
