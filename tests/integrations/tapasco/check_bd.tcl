set_param general.maxThreads 4
set root [file normalize [file join [file dirname [info script]] ../../..]]
if {[llength $argv] != 3} {error "Specify the TaPaSCo Vivado directory, output directory and port count."}
lassign $argv tapasco output count
if {$count ni {1 2 4}} {error "The port count must be one, two or four."}
set output [file normalize $output]
set ::env(TAPASCO_HOME_TCL) [file normalize $tapasco]
namespace eval ::tapasco {
    proc is_feature_enabled {name} {expr {$name in {SFPPLUS ETHERNETFLOW}}}
    proc register_plugin {args} {}
}
namespace eval ::platform {
    proc get_platform_base_address {} {return 0x20100000000}
    source $::env(TAPASCO_HOME_TCL)/platform/versal/plugins/dcmac.tcl
    source $::env(TAPASCO_HOME_TCL)/platform/v80/plugins/dcmac.tcl
    namespace eval sfpplus {
        proc parse_mode {} {return 200G}
        proc parse_configuration {validation} {
            set ports {}
            for {set n 0} {$n < $::count} {incr n} {
                dict set ports $n [dict create name $n physical_port $n ic_sync false]
            }
            return $ports
        }
        proc get_physical_port_dict {ports} {
            set result {}
            dict for {name port} $ports {dict set result [dict get $port physical_port] $name}
            return $result
        }
    }
}
source [file join $root integrations tapasco plugin ethernetflow.tcl]
create_project -force ethernetflow_bd $output -part xcv80-lsva4737-2MHP-e-S
set_property board_part xilinx.com:v80:part0:1.0 [current_project]
::platform::ethernetflow::prepare
create_bd_design ethernetflow_bd
create_bd_cell -type hier network
current_bd_instance /network
set clk [create_bd_pin -dir I -type clk design_clk]
set reset [create_bd_pin -dir I -type rst design_peripheral_aresetn]
current_bd_instance /
set clock_port [create_bd_port -dir I -type clk -freq_hz 300000000 design_clock]
set reset_port [create_bd_port -dir I -type rst design_reset_n]
set_property CONFIG.POLARITY ACTIVE_LOW $reset_port
connect_bd_net $clock_port $clk
connect_bd_net $reset_port $reset
current_bd_instance /network
for {set n 0} {$n < $count} {incr n} {
    create_bd_intf_pin -mode Master -vlnv xilinx.com:interface:axis_rtl:1.0 AXIS_RX_$n
    create_bd_intf_pin -mode Slave -vlnv xilinx.com:interface:axis_rtl:1.0 AXIS_TX_$n
    foreach signal {sfp_tx_clock sfp_rx_clock} {create_bd_pin -dir O -type clk ${signal}_$n}
    foreach signal {sfp_tx_resetn sfp_rx_resetn} {create_bd_pin -dir O -type rst ${signal}_$n}
}
::platform::dcmac::generate_cores 200G [::platform::sfpplus::get_physical_port_dict [::platform::sfpplus::parse_configuration false]]
proc same_net {first second} {
    set a [get_bd_nets -of_objects [get_bd_pins $first]]
    set b [get_bd_nets -of_objects [get_bd_pins $second]]
    if {[llength $a] != 1 || $a ne $b} {error "The network connection is incorrect: $first and $second."}
}
foreach core [get_bd_cells -hier -filter {VLNV =~ xilinx.com:ip:dcmac:*}] {
    set parent [file dirname $core]
    same_net $core/rx_channel_flush $parent/ethernetflow_pause/channel_flush
    same_net $core/tx_channel_flush $parent/ethernetflow_pause/channel_flush
    if {[get_property VLNV $core] eq "xilinx.com:ip:dcmac:3.0"} {
        foreach {parameter expected} {IS_GT_WIZ_OLD 1 USE_AXIS_ALMOSTFULL_INDICATION 0 ENABLE_ALL_PORTS 0} {
            if {[get_property CONFIG.$parameter $core] != $expected} {error "The DCMAC setting $parameter is incorrect."}
        }
        same_net $core/gt_reset_all_in $parent/concat_rst_axis/dout
        for {set bit 0} {$bit < 6} {incr bit} {
            same_net $parent/concat_rst_axis/In$bit $parent/proc_sys_reset/peripheral_reset
        }
    } else {
        same_net $core/gt_reset_all_in $parent/proc_sys_reset/peripheral_reset
    }
    puts "DCMAC core $core uses [get_property VLNV $core]."
}
for {set physical 0} {$physical < $count} {incr physical} {
    set core [expr {$physical / 2}]
    set native [expr {$physical < 2 ? $physical * 2 : (3 - $physical) * 2}]
    set parent /network/dcmac$core
    set port $parent/ethernetflow_$physical
    same_net $port/gt_startup_reset $parent/proc_sys_reset/peripheral_reset
    same_net $port/pause_honored $parent/ethernetflow_pause/honored_$native
    same_net $port/paused $parent/ethernetflow_pause/paused_$native
    same_net $port/pause_stop $parent/ethernetflow_pause/stop_$native
    same_net $port/channel_flush $parent/ethernetflow_pause/flush_$native
    same_net $port/channel_flush $parent/ethernetflow_pause/flush_[expr {$native + 1}]
    for {set lane 0} {$lane < 4} {incr lane} {
        set gt [expr {$native * 2 + $lane}]
        same_net $port/gt_rx_reset $parent/dcmac$core/gt_reset_rx_datapath_in_$gt
        same_net $parent/proc_sys_reset/peripheral_reset $parent/dcmac$core/gt_reset_tx_datapath_in_$gt
        foreach direction {rx tx} {
            same_net $port/gt_${direction}_reset_done_$lane $parent/dcmac$core/gt_${direction}_reset_done_out_$gt
            foreach {field suffix} {data tdata ena tuser_ena eop tuser_eop err tuser_err mty tuser_mty} {
                same_net $port/${direction}_seg_${field}_$lane $parent/dcmac$core/${direction}_axis_${suffix}$gt
            }
        }
        same_net $port/tx_seg_sop_$lane $parent/dcmac$core/tx_axis_tuser_sop$gt
    }
}
current_bd_instance /
foreach pin [get_bd_intf_pins -of_objects [get_bd_cells network]] {
    if {![string match S_* [get_property NAME $pin]]} {make_bd_intf_pins_external $pin}
}
set host_clock [create_bd_port -dir I -type clk -freq_hz 200000000 host_clock]
set host_reset [create_bd_port -dir I -type rst host_reset_n]
set_property CONFIG.POLARITY ACTIVE_LOW $host_reset
set host [create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:aximm_rtl:1.0 HOST]
set_property -dict [list CONFIG.ADDR_WIDTH 64 CONFIG.DATA_WIDTH 32 CONFIG.PROTOCOL AXI4LITE CONFIG.FREQ_HZ 200000000] $host
set_property CONFIG.ASSOCIATED_BUSIF HOST $host_clock
set_property CONFIG.ASSOCIATED_RESET host_reset_n $host_clock
create_bd_cell -type hier memory
current_bd_instance /memory
set host_pin [create_bd_intf_pin -mode Slave -vlnv xilinx.com:interface:aximm_rtl:1.0 S_HOST]
set host_clk_pin [create_bd_pin -dir I -type clk host_clock]
set host_rst_pin [create_bd_pin -dir I -type rst host_reset_n]
set app_clk_pin [create_bd_pin -dir I -type clk design_clock]
set sc [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 host_sc]
set_property -dict [list CONFIG.NUM_SI 1 CONFIG.NUM_MI 1 CONFIG.NUM_CLKS 2] $sc
connect_bd_intf_net $host_pin [get_bd_intf_pins $sc/S00_AXI]
connect_bd_net $host_clk_pin [get_bd_pins $sc/aclk]
connect_bd_net $app_clk_pin [get_bd_pins $sc/aclk1]
connect_bd_net $host_rst_pin [get_bd_pins $sc/aresetn]
set gpio [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio:2.0 existing_control]
connect_bd_net $host_clk_pin [get_bd_pins $gpio/s_axi_aclk]
connect_bd_net $host_rst_pin [get_bd_pins $gpio/s_axi_aresetn]
connect_bd_intf_net [get_bd_intf_pins $sc/M00_AXI] [get_bd_intf_pins $gpio/S_AXI]
current_bd_instance /
connect_bd_intf_net $host $host_pin
connect_bd_net $host_clock $host_clk_pin
connect_bd_net $host_reset $host_rst_pin
connect_bd_net $clock_port $app_clk_pin
::platform::ethernetflow::connect_control
source $::env(TAPASCO_HOME_TCL)/platform/common/addressmap.tcl
set mapping [::platform::ethernetflow::addressmap]
if {[dict size $mapping] != $count + ($count + 1) / 2} {error "The component count is incorrect."}
dict for {master description} $mapping {
    lassign $description base stride size component
    set master_pin [get_bd_intf_pins /memory/$master]
    addressmap::assign_address {} $master_pin $base $stride $size $component
    set segments [get_bd_addr_segs -addressables -of_objects $master_pin]
    if {[llength $segments] != 1} {error "Each component must have one register aperture."}
    assign_bd_address -offset $base -range $size -target_address_space [get_bd_addr_spaces HOST] $segments
}
assign_bd_address -offset 0 -range 0x10000 -target_address_space [get_bd_addr_spaces HOST] [get_bd_addr_segs /memory/existing_control/S_AXI/Reg]
validate_bd_design
save_bd_design
write_bd_tcl -force [file join $output plugin.tcl]
puts "PASS: EthernetFlow DCMAC block design with $count ports"
exit 0
