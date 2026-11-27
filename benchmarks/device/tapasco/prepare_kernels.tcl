# Copyright (c) 2026 Gerrit Pape.
# SPDX-License-Identifier: MIT

if {[llength $argv] != 1} {error "Specify an empty build directory."}
set output [file normalize [lindex $argv 0]]
set root [file normalize [file join [file dirname [info script]] ../../..]]
set frequency 250
proc quote_json {value} {
    return "\"[string map [list \\ \\\\ \" \\\" \n \\n \r \\r \t \\t] $value]\""
}
proc write_text {path text} {
    set handle [open $path w]
    puts $handle $text
    close $handle
}
foreach {name id arguments} {
    eth_send 3001 {
        status reference dst_mac_hi value dst_mac_lo value src_mac_hi value src_mac_lo value
        ethertype value packet_size value frames value source_id value pattern_seed value
        gap_frames value gap_cycles value ack_mode value ack_timeout_cycles value message_frames value last_frame_bytes value
    }
    eth_recv 3002 {
        capture_mem reference status reference local_mac_hi value local_mac_lo value group_mac_hi value group_mac_lo value
        ethertype value packet_size value expected_frames value capture_beats value idle_timeout_cycles value
        pattern_seed value read_interval value ack_mode value message_frames value last_frame_bytes value
        second_group_mac_hi value second_group_mac_lo value
    }
} {
    set directory [file join $output kernel ${name}_1024]
    file mkdir $directory
    set flags [list -std=c++17 -DETHERNET_FLOW_TEST_DATA_WIDTH=1024 -DETHERNET_FLOW_TAPASCO \
        -D${name}=${name}_1024 -I[file join $root include] -I[file join $root benchmarks kernels]]
    set encoded_flags {}
    foreach flag $flags {lappend encoded_flags [quote_json $flag]}
    set encoded_args {}
    foreach {arg passing} $arguments {
        lappend encoded_args [format {{"Name":"%s","Passing":"by %s"}} $arg $passing]
    }
    write_text [file join $directory kernel.json] [format {
{
  "Name":"%s_1024",
  "Id":%d,
  "Version":"1.0",
  "TopFunction":"%s_1024",
  "Files":[%s],
  "CompilerFlags":[%s],
  "OtherDirectives":"directives.tcl",
  "Arguments":[%s]
}
} $name $id $name [quote_json [file join $root benchmarks kernels ${name}.cpp]] [join $encoded_flags ,] [join $encoded_args ,]]
    write_text [file join $directory directives.tcl] [format {
create_clock -period %s
config_rtl -reset_level low
} [expr {1000.0 / $frequency}]]
}
puts "Prepared the 1024 bit benchmark kernels for $frequency MHz in $output."
