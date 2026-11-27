# Reports the routed utilization, timing and clock domain crossings of every EthernetFlow compute unit.
# v++ appends this hook to its own route hook and runs it in the implementation run directory.
# A failed report only warns, so it cannot fail the implementation.

# Writes the worst path of every path group that the query selects, a path group holds the paths that end in one clock.
proc write_paths {channel name scope check args} {
    foreach path [get_timing_paths -quiet -$check -sort_by group -max_paths 1 -nworst 1 -no_report_unconstrained {*}$args] {
        set fields [list path $name $scope $check]
        foreach property {STARTPOINT_CLOCK ENDPOINT_CLOCK REQUIREMENT SLACK LOGIC_LEVELS STARTPOINT_PIN ENDPOINT_PIN} {
            lappend fields [get_property -quiet $property $path]
        }
        puts $channel [join $fields "\t"]
    }
}

foreach core [get_cells -quiet -hierarchical -filter {NAME =~ "*/ethernet_flow_*/inst"}] {
    if {![regexp {/(ethernet_flow_[0-9]+)/inst$} $core -> name]} {
        continue
    }
    if {[catch {report_utilization -hierarchical -hierarchical_depth 3 -cells $core -file ${name}_hierarchy_util_routed.rpt} message]} {
        puts "WARNING: no hierarchical utilization of $name: $message"
    }
    # The clocks of the core by their role, then the worst setup and hold path per clock inside the core and through each interface.
    # Paths through an interface run between the core and the logic that the application connects to it.
    if {[catch {
        set channel [open ${name}_timing_routed.tsv w]
        foreach {role pin} {kernel ap_clk mac_tx ethernet_flow_io_0/tx_clk mac_rx ethernet_flow_io_0/rx_clk init init_clk} {
            foreach clock [get_clocks -quiet -of_objects [get_pins -quiet $core/$pin]] {
                puts $channel [join [list clock $name $role [get_property NAME $clock] [get_property PERIOD $clock]] "\t"]
            }
        }
        set registers [filter -quiet [all_registers] "NAME =~ \"$core/*\""]
        set pins [get_pins -quiet -of_objects $core]
        foreach check {setup hold} {
            write_paths $channel $name inside $check -from $registers -to $registers
            foreach {scope pattern} {tx_axis tx_axis_* rx_axis rx_axis_* s_axi_control s_axi_control_* reset ap_rst_n} {
                set through [filter -quiet $pins "REF_PIN_NAME =~ $pattern"]
                if {[llength $through] > 0} {
                    write_paths $channel $name $scope $check -through $through
                }
            }
        }
        close $channel
    } message]} {
        puts "WARNING: no timing of $name: $message"
    }
    # The summary counts the crossing endpoints per clock pair, the findings list every crossing that is not known to be safe.
    if {[catch {
        report_cdc -cells $core -file ${name}_cdc_routed.rpt
        report_cdc -cells $core -details -severity Critical -file ${name}_cdc_findings_routed.rpt
        report_cdc -cells $core -details -severity Warning -append -file ${name}_cdc_findings_routed.rpt
    } message]} {
        puts "WARNING: no clock domain crossings of $name: $message"
    }
}
