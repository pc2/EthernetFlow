if {[llength $argv] != 3} {error "Specify the TaPaSCo Vivado directory, benchmark build directory and output directory."}
lassign $argv tapasco previous output
set root [file normalize [file join [file dirname [info script]] ../../..]]
set output [file normalize $output]
set_param general.maxThreads 4
namespace eval ::tapasco {
    proc is_feature_enabled {name} {return false}
    proc register_plugin {args} {}
    proc get_feature {name} {return $::configuration}
    proc get_composition {} {
        return [dict create 0 [dict create count 4 vlnv esa.cs.tu-darmstadt.de:hls:eth_send_1024:1.0] \
            1 [dict create count 4 vlnv esa.cs.tu-darmstadt.de:hls:eth_recv_1024:1.0]]
    }
}
namespace eval ::platform {
    source [file join $::tapasco platform common plugins sfpplus.tcl]
}
source [file join $root benchmarks images tapasco benchmark.tcl]
create_project -force benchmark_connections $output -part xcv80-lsva4737-2MHP-e-S
set repositories {}
foreach kind {eth_send eth_recv} {
    lappend repositories [file normalize [file join $previous core ${kind}_1024 axi4mm v80 hls axi4mm solution impl ip]]
}
set_property ip_repo_paths $repositories [current_project]
update_ip_catalog
create_bd_design benchmark_connections
create_bd_cell -type hier arch
current_bd_instance /arch
create_bd_pin -dir I -type clk design_clk
create_bd_pin -dir I -type rst design_peripheral_aresetn
set ports {}
set pes {}
foreach port {0 1 2 3} {
    lappend ports [dict create name network$port physical_port $port ic_sync false mode singular]
    foreach {kind index interface direction} {eth_send 0 tx_axis tx eth_recv 1 rx_axis rx} {
        lappend pes [dict create ID ${kind}_1024 Count 1 mappings [list [dict create interface $interface direction $direction port network$port]]]
        set name [format target_ip_%02d_%03d $index $port]
        create_bd_cell -type hier $name
        current_bd_instance $name
        set ip [create_bd_cell -type ip -vlnv esa.cs.tu-darmstadt.de:hls:${kind}_1024:1.0 internal_$name]
        connect_bd_net [get_bd_pins /arch/design_clk] [get_bd_pins $ip/ap_clk]
        connect_bd_net [get_bd_pins /arch/design_peripheral_aresetn] [get_bd_pins $ip/ap_rst_n]
        current_bd_instance /arch
    }
}
set configuration [dict create ports $ports pes $pes]
current_bd_instance /
set ::platform::sfpplus::connected_ports [::platform::sfpplus::parse_configuration false]
::platform::ethernetflow::benchmark::connect_acknowledgements
set identities {}
dict for {name config} $::platform::sfpplus::connected_ports {
    set port [dict get $config physical_port]
    foreach {list base kind} {sender_list 3001 eth_send reciever_list 3002 eth_recv} {
        set cell [file dirname [lindex [dict get $config $list] 0]]
        set id [lindex [::platform::ethernetflow::benchmark::identify_kernel "esa.cs.tu-darmstadt.de:hls:${kind}_1024:1.0" $cell/s_axi_control] 0]
        if {$id != $base + 2 * $port} {error "The runtime kernel identifier does not match its physical port."}
        lappend identities $id
    }
    foreach ack {loopback_ack pair_ack} {
        set peer [expr {$ack eq "pair_ack" ? ($port ^ 2) : $port}]
        set receiver [file dirname [file dirname [lindex [dict get $config reciever_list] 0]]]
        set peer_config [dict get $::platform::sfpplus::connected_ports network$peer]
        set sender [file dirname [file dirname [lindex [dict get $peer_config sender_list] 0]]]
        foreach {endpoint fifo_pin} [list $receiver/$ack S_AXIS $sender/$ack M_AXIS] {
            set a [get_bd_intf_nets -of_objects [get_bd_intf_pins $endpoint]]
            set b [get_bd_intf_nets -of_objects [get_bd_intf_pins /arch/ethernetflow_${port}_$ack/$fifo_pin]]
            if {[llength $a] != 1 || $a ne $b} {error "The acknowledgement is connected to the wrong physical port: $endpoint."}
        }
    }
}
if {[lsort -integer $identities] ne {3001 3002 3003 3004 3005 3006 3007 3008}} {error "The kernel identifiers are not unique."}
save_bd_design
puts "PASS: Eight HLS kernels have unique physical port identities and acknowledgements cross both cable pairs."
exit 0
