# Reports the routed utilization of every EthernetFlow compute unit down to its submodules.
# v++ appends this hook to its own route hook and runs it in the implementation run directory.
# A failed report only warns, so it cannot fail the implementation.
foreach core [get_cells -quiet -hierarchical -filter {NAME =~ "*/ethernet_flow_*/inst"}] {
    if {![regexp {/(ethernet_flow_[0-9]+)/inst$} $core -> name]} {
        continue
    }
    if {[catch {report_utilization -hierarchical -hierarchical_depth 3 -cells $core -file ${name}_hierarchy_util_routed.rpt} message]} {
        puts "WARNING: no hierarchical utilization of $name: $message"
    }
}
