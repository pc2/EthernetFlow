# Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
# SPDX-License-Identifier: MIT

namespace eval ::platform::ethernetflow {
    variable root [file normalize [file join [file dirname [info script]] ../..]]
    variable controls {}
    variable physical_by_name {}
    variable gt_ports {}

    proc prepare {} {
        variable root
        variable controls
        variable physical_by_name
        set controls {}
        set physical_by_name {}
        if {![::tapasco::is_feature_enabled SFPPLUS] || [::platform::sfpplus::parse_mode] ne "200G"} {
            error "EthernetFlow requires SFPPLUS in 200G mode."
        }
        set ports [::platform::sfpplus::parse_configuration true]
        dict for {name port} $ports {
            if {[dict get $port ic_sync]} {
                error "EthernetFlow port $name requires ic_sync false because its FIFOs cross the clocks."
            }
        }
        dict for {physical name} [::platform::sfpplus::get_physical_port_dict $ports] {
            dict set physical_by_name $name $physical
        }
        set generated [file join [get_property DIRECTORY [current_project]] ethernetflow]
        file mkdir $generated
        set header [open [file join $generated ethernet_flow_define.v] w]
        dict for {key value} {
            RX_FIFO_DEPTH 1024 RX_FIFO_DEPTH_LOG2 10 RX_FIFO_PROG_FULL 512 RX_FIFO_PROG_EMPTY 128
            TX_FIFO_DEPTH 256 TX_FIFO_DEPTH_LOG2 8 FEC 4'd2 MAX_FRAME 14'd9216
            PAUSE_QUANTA 16'd65535 PAUSE_REFRESH 16'd32767 PAUSE_CLASS 4'd11
            RX_FILTER 1'b1 RX_FILTER_GROUPS 32
        } {
            puts $header "\`undef ETHERNET_FLOW_$key"
            puts $header "\`define ETHERNET_FLOW_$key $value"
        }
        close $header
        add_files -norecurse [file join $generated ethernet_flow_define.v]
        set_property file_type {Verilog Header} [get_files [file join $generated ethernet_flow_define.v]]
        set_property include_dirs [concat [get_property include_dirs [current_fileset]] $generated] [current_fileset]
        foreach name {application_monitor control_s_axi filter io padding pause register_slice sync_bus tx_guard} {
            add_files -norecurse [file join $root rtl core ethernet_flow_${name}.v]
        }
        add_files -norecurse [glob [file join $root rtl mac dcmac *.sv]]
        add_files -norecurse [glob [file join $root rtl mac dcmac *_bd.v]]
        set_property XPM_LIBRARIES {XPM_CDC XPM_MEMORY XPM_FIFO} [current_project]
        update_compile_order -fileset sources_1
        return
    }

    proc configure_core {core modes} {
        for {set p 0} {$p < 6} {incr p} {
            set flow [expr {[lindex $modes $p] eq "200GAUI-4"}]
            set_property CONFIG.MAC_PORT${p}_RX_FLOW_C0 $flow $core
            set_property CONFIG.MAC_PORT${p}_TX_FLOW_C0 $flow $core
        }
    }

    proc constant {name width value} {
        set cell [create_bd_cell -type inline_hdl -vlnv xilinx.com:inline_hdl:ilconstant:1.0 $name]
        set_property -dict [list CONFIG.CONST_WIDTH $width CONFIG.CONST_VAL $value] $cell
        return [get_bd_pins $cell/dout]
    }

    proc concat_bus {name inputs output} {
        set cell [create_bd_cell -type inline_hdl -vlnv xilinx.com:inline_hdl:ilconcat:1.0 $name]
        set_property CONFIG.NUM_PORTS [llength $inputs] $cell
        set n 0
        foreach input $inputs {
            connect_bd_net $input [get_bd_pins $cell/In$n]
            incr n
        }
        connect_bd_net [get_bd_pins $cell/dout] $output
        return $cell
    }

    proc slice_bus {name input width first count output} {
        set cell [create_bd_cell -type ip -vlnv xilinx.com:ip:xlslice:1.0 $name]
        set_property -dict [list CONFIG.DIN_WIDTH $width CONFIG.DIN_FROM [expr {$first + $count - 1}] \
            CONFIG.DIN_TO $first CONFIG.DOUT_WIDTH $count] $cell
        connect_bd_net $input [get_bd_pins $cell/Din]
        connect_bd_net [get_bd_pins $cell/Dout] $output
    }

    proc expose_control {name interface offset size} {
        variable controls
        set parent [current_bd_instance .]
        set local [create_bd_intf_pin -mode Slave -vlnv xilinx.com:interface:aximm_rtl:1.0 S_$name]
        connect_bd_intf_net $local $interface
        current_bd_instance /network
        set outer [create_bd_intf_pin -mode Slave -vlnv xilinx.com:interface:aximm_rtl:1.0 S_$name]
        connect_bd_intf_net $outer $local
        current_bd_instance $parent
        lappend controls [list $name $offset $size]
    }

    proc create_shared {core index clk rst_n rst} {
        variable gt_ports
        set gt_ports {}
        set shared [create_bd_cell -type module -reference ethernet_flow_dcmac_pause_bd ethernetflow_pause]
        connect_bd_net $clk [get_bd_pins $shared/clk]
        connect_bd_net $rst_n [get_bd_pins $shared/rst_n]
        foreach signal {rx_pause_req rx_pause_req_id rx_pause_ack rx_pause_ack_id} {
            connect_bd_net [get_bd_pins $core/$signal] [get_bd_pins $shared/$signal]
        }
        foreach signal {rx_channel_flush tx_channel_flush} {
            set pin [get_bd_pins $core/$signal]
            disconnect_bd_net [get_bd_nets -of_objects $pin] $pin
        }
        foreach name {honored paused flush} {
            set cell [create_bd_cell -type inline_hdl -vlnv xilinx.com:inline_hdl:ilconcat:1.0 ethernetflow_$name]
            set_property CONFIG.NUM_PORTS 6 $cell
        }
        connect_bd_net [get_bd_pins ethernetflow_honored/dout] [get_bd_pins $shared/honored]
        connect_bd_net [get_bd_pins ethernetflow_paused/dout] [get_bd_pins $shared/paused]
        connect_bd_net [get_bd_pins ethernetflow_flush/dout] [get_bd_pins $core/rx_channel_flush] [get_bd_pins $core/tx_channel_flush]
        expose_control DCMAC$index [get_bd_intf_pins $core/s_axi] [expr {0x100000 + $index * 0x40000}] 0x40000
    }

    proc create_port {core index port lane name clk rst_n} {
        variable physical_by_name
        variable gt_ports
        set physical [dict get $physical_by_name $name]
        set cell [create_bd_cell -type module -reference ethernet_flow_dcmac_port_bd ethernetflow_$name]
        set_property -dict [list CONFIG.DCMAC_INDEX $index CONFIG.DCMAC_PORT $port] $cell
        connect_bd_net [get_bd_pins axi_aclk] [get_bd_pins $cell/ap_clk]
        connect_bd_net [get_bd_pins axi_aresetn] [get_bd_pins $cell/ap_rst_n]
        connect_bd_net $clk [get_bd_pins $cell/mac_clk]
        connect_bd_net $rst_n [get_bd_pins $cell/mac_rst_n]
        lappend gt_ports [list $cell $name $lane]
        expose_control ETHERNETFLOW$physical [get_bd_intf_pins $cell/s_axi_control] [expr {0x40000 + $physical * 0x10000}] 0x1000
        set rx [create_bd_intf_pin -mode Master -vlnv xilinx.com:interface:axis_rtl:1.0 RX$name]
        set tx [create_bd_intf_pin -mode Slave -vlnv xilinx.com:interface:axis_rtl:1.0 TX$name]
        connect_bd_intf_net $rx [get_bd_intf_pins $cell/rx_axis]
        connect_bd_intf_net $rx [get_bd_intf_pins /network/AXIS_RX_$name]
        connect_bd_intf_net $tx [get_bd_intf_pins $cell/tx_axis]
        connect_bd_intf_net $tx [get_bd_intf_pins /network/AXIS_TX_$name]
        foreach {field suffix width} {data tdata 128 ena tuser_ena 1 eop tuser_eop 1 err tuser_err 1 mty tuser_mty 4} {
            set inputs {}
            for {set s 0} {$s < 4} {incr s} {
                lappend inputs [get_bd_pins $core/rx_axis_${suffix}[expr {$lane + $s}]]
            }
            concat_bus rx_${name}_$field $inputs [get_bd_pins $cell/rx_seg_$field]
        }
        foreach {field suffix width} {data tdata 128 ena tuser_ena 1 sop tuser_sop 1 eop tuser_eop 1 err tuser_err 1 mty tuser_mty 4} {
            for {set s 0} {$s < 4} {incr s} {
                slice_bus tx_${name}_${field}_$s [get_bd_pins $cell/tx_seg_$field] [expr {4 * $width}] \
                    [expr {$s * $width}] $width [get_bd_pins $core/tx_axis_${suffix}[expr {$lane + $s}]]
            }
        }
        connect_bd_net [get_bd_pins $core/rx_axis_tvalid_$port] [get_bd_pins $cell/rx_seg_valid]
        connect_bd_net [get_bd_pins $core/tx_axis_tvalid_$port] [get_bd_pins $cell/tx_seg_valid]
        connect_bd_net [get_bd_pins $core/tx_axis_tready_$port] [get_bd_pins $cell/tx_seg_ready]
        connect_bd_net [get_bd_pins $cell/pause_honored] [get_bd_pins ethernetflow_honored/In$port] [get_bd_pins $core/c${port}_ctl_rx_pause_enable]
        connect_bd_net [get_bd_pins $cell/paused] [get_bd_pins ethernetflow_paused/In$port]
        connect_bd_net [get_bd_pins $cell/tx_pause_req] [get_bd_pins $core/tx_pause_req_$port]
        connect_bd_net [get_bd_pins $cell/tx_pause_enable] [get_bd_pins $core/c${port}_ctl_tx_pause_enable]
        connect_bd_net [get_bd_pins $cell/channel_flush] [get_bd_pins ethernetflow_flush/In$port] [get_bd_pins ethernetflow_flush/In[expr {$port + 1}]]
        slice_bus stop_$name [get_bd_pins ethernetflow_pause/stop] 6 $port 1 [get_bd_pins $cell/pause_stop]
        return $cell
    }

    proc finish_shared {core active rst} {
        variable gt_ports
        foreach entry $gt_ports {
            lassign $entry cell name lane
            set gt_reset [create_bd_cell -type ip -vlnv xilinx.com:ip:util_vector_logic:2.0 gt_rx_reset_$name]
            set_property -dict [list CONFIG.C_SIZE 1 CONFIG.C_OPERATION or] $gt_reset
            connect_bd_net $rst [get_bd_pins $gt_reset/Op1]
            connect_bd_net [get_bd_pins $cell/gt_rx_reset] [get_bd_pins $gt_reset/Op2]
            set rx_done {}
            set tx_done {}
            for {set s 0} {$s < 4} {incr s} {
                set gt [expr {$lane + $s}]
                set pin [get_bd_pins $core/gt_reset_rx_datapath_in_$gt]
                disconnect_bd_net [get_bd_nets -of_objects $pin] $pin
                connect_bd_net [get_bd_pins $gt_reset/Res] $pin
                lappend rx_done [get_bd_pins $core/gt_rx_reset_done_out_$gt]
                lappend tx_done [get_bd_pins $core/gt_tx_reset_done_out_$gt]
            }
            concat_bus gt_rx_done_$name $rx_done [get_bd_pins $cell/gt_rx_reset_done]
            concat_bus gt_tx_done_$name $tx_done [get_bd_pins $cell/gt_tx_reset_done]
        }
        set zero [constant ethernetflow_zero 1 0]
        set zero9 [constant ethernetflow_zero9 9 0]
        for {set p 0} {$p < 6} {incr p} {
            connect_bd_net $zero [get_bd_pins $core/tx_resend_pause_$p]
            if {$p ni $active} {
                connect_bd_net $zero [get_bd_pins ethernetflow_paused/In$p]
                connect_bd_net $zero9 [get_bd_pins ethernetflow_honored/In$p] \
                    [get_bd_pins $core/tx_pause_req_$p] [get_bd_pins $core/c${p}_ctl_tx_pause_enable] [get_bd_pins $core/c${p}_ctl_rx_pause_enable]
            }
            if {[llength [get_bd_nets -quiet -of_objects [get_bd_pins ethernetflow_flush/In$p]]] == 0} {
                connect_bd_net $rst [get_bd_pins ethernetflow_flush/In$p]
            }
        }
    }

    proc connect_control {} {
        variable controls
        set previous [current_bd_instance .]
        current_bd_instance /memory
        set sc [get_bd_cells host_sc]
        set next [get_property CONFIG.NUM_MI $sc]
        set_property CONFIG.NUM_MI [expr {$next + [llength $controls]}] $sc
        foreach entry $controls {
            lassign $entry name offset size
            set master [create_bd_intf_pin -mode Master -vlnv xilinx.com:interface:aximm_rtl:1.0 M_$name]
            connect_bd_intf_net [get_bd_intf_pins $sc/[format M%02d_AXI $next]] $master
            current_bd_instance /
            connect_bd_intf_net $master [get_bd_intf_pins /network/S_$name]
            current_bd_instance /memory
            incr next
        }
        current_bd_instance $previous
        return
    }

    proc addressmap {{args {}}} {
        variable controls
        foreach entry $controls {
            lassign $entry name offset size
            lappend args M_$name [list [expr {[::platform::get_platform_base_address] + $offset}] 0 $size PLATFORM_COMPONENT_$name]
        }
        return $args
    }

    proc select_top {} {
        set top [::platform::get_bd_name]_wrapper
        if {[llength [get_files -quiet */${top}.v]] != 1} {
            error "The generated TaPaSCo system wrapper is missing or ambiguous."
        }
        set_property top $top [get_filesets sources_1]
        update_compile_order -fileset sources_1
        puts "EthernetFlow system top: [get_property top [get_filesets sources_1]]"
        return
    }

    proc configure_backpressure {} {
        set cores [get_cells -hier -filter {REF_NAME == DCMAC}]
        if {![llength $cores]} {error "The EthernetFlow image has no native DCMAC cells."}
        foreach core $cores {
            # The hard core attribute initializes shared register 0x034 for immediate TREADY backpressure.
            set_property CTL_RSVD7 32'h00000000 $core
            if {[string tolower [get_property CTL_RSVD7 $core]] ne "32'h00000000"} {
                error "The DCMAC backpressure attribute could not be set to zero: $core."
            }
            puts "EthernetFlow TREADY backpressure: $core CTL_RSVD7=[get_property CTL_RSVD7 $core]."
        }
        return
    }
}
::tapasco::register_plugin ::platform::ethernetflow::prepare pre-arch
::tapasco::register_plugin ::platform::ethernetflow::connect_control pre-wiring
::tapasco::register_plugin ::platform::ethernetflow::addressmap post-address-map
::tapasco::register_plugin ::platform::ethernetflow::select_top post-wrapper
::tapasco::register_plugin ::platform::ethernetflow::configure_backpressure post-impl
