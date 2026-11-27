# Copyright (c) 2026 Gerrit Pape.
# SPDX-License-Identifier: MIT

namespace eval ::platform::ethernetflow::benchmark {
    variable identities {}
    proc stream_pin {cell name mode} {
        set previous [current_bd_instance .]
        if {[get_property TYPE [get_bd_cells $cell]] eq "hier"} {
            set inner [get_bd_cells -hierarchical -filter "NAME =~ $cell/* && (VLNV =~ *:eth_send_1024:* || VLNV =~ *:eth_recv_1024:*)"]
            if {[llength $inner] != 1} {error "The benchmark wrapper must contain one HLS kernel: $cell."}
            set cell [lindex $inner 0]
        }
        set parent [file dirname $cell]
        set pin [get_bd_intf_pins $cell/$name]
        if {$parent ne "/arch"} {
            current_bd_instance $parent
            set outer [create_bd_intf_pin -mode $mode -vlnv xilinx.com:interface:axis_rtl:1.0 $name]
            connect_bd_intf_net $pin $outer
            set pin $outer
        }
        current_bd_instance $previous
        return $pin
    }

    proc connect_acknowledgements {} {
        variable identities
        set identities {}
        set previous [current_bd_instance .]
        current_bd_instance /
        set ports $::platform::sfpplus::connected_ports
        set senders {}
        set receivers {}
        dict for {name config} $ports {
            set physical [dict get $config physical_port]
            foreach {key role base} {sender_list senders 3001 reciever_list receivers 3002} {
                set streams [dict get $config $key]
                if {[llength $streams] != 1} {
                    error "Each benchmark port requires one sender and one receiver."
                }
                set cell [file dirname [lindex $streams 0]]
                dict set $role $physical $cell
                dict set identities $cell [expr {$base + 2 * $physical}]
            }
        }
        if {[lsort -integer [dict keys $senders]] ne {0 1 2 3}} {
            error "The paired benchmark requires physical ports zero through three."
        }
        foreach physical {0 1 2 3} {
            foreach name {loopback_ack pair_ack} {
                set target [expr {$name eq "pair_ack" ? ($physical ^ 2) : $physical}]
                set source [stream_pin [dict get $receivers $physical] $name Master]
                set sink [stream_pin [dict get $senders $target] $name Slave]
                current_bd_instance /arch
                set fifo [create_bd_cell -type ip -vlnv xilinx.com:ip:axis_data_fifo:2.0 ethernetflow_${physical}_$name]
                set_property -dict [list CONFIG.TDATA_NUM_BYTES 1 CONFIG.FIFO_DEPTH 32 \
                    CONFIG.HAS_TLAST 1 CONFIG.HAS_TKEEP 1 CONFIG.HAS_TSTRB 1] $fifo
                connect_bd_intf_net $source [get_bd_intf_pins $fifo/S_AXIS]
                connect_bd_intf_net [get_bd_intf_pins $fifo/M_AXIS] $sink
                connect_bd_net [get_bd_pins design_clk] [get_bd_pins $fifo/s_axis_aclk]
                connect_bd_net [get_bd_pins design_peripheral_aresetn] [get_bd_pins $fifo/s_axis_aresetn]
            }
        }
        current_bd_instance $previous
        return
    }

    proc identify_kernel {vlnv interface} {
        variable identities
        dict for {cell id} $identities {
            if {[string match "$cell/*" $interface]} {
                return [list $id $vlnv]
            }
        }
        if {[string match *:eth_send_1024:* $vlnv] || [string match *:eth_recv_1024:* $vlnv]} {
            error "The benchmark control interface has no physical port mapping: $interface."
        }
        return
    }

    proc report_implementation {} {
        report_timing_summary -report_unconstrained -check_timing_verbose -max_paths 20 -file ethernetflow_timing.rpt
        report_clock_interaction -file ethernetflow_clocks.rpt
        report_cdc -file ethernetflow_cdc.rpt
        report_utilization -hierarchical -file ethernetflow_utilization.rpt
        write_checkpoint -force ethernetflow_routed.dcp
        foreach delay {max min} {
            if {[llength [get_timing_paths -quiet -delay_type $delay -slack_lesser_than 0 -max_paths 1]]} {
                error "EthernetFlow has negative $delay timing slack, inspect ethernetflow_timing.rpt."
            }
        }
        if {[::tapasco::get_wpws_from_timing_report ethernetflow_timing.rpt] < 0} {
            error "EthernetFlow has negative pulse width slack, inspect ethernetflow_timing.rpt."
        }
        return
    }
}
::tapasco::register_plugin ::platform::ethernetflow::benchmark::connect_acknowledgements pre-wiring
::tapasco::register_plugin ::platform::ethernetflow::benchmark::identify_kernel status-core-interface
::tapasco::register_plugin ::platform::ethernetflow::benchmark::report_implementation post-impl
