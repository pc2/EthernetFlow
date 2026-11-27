source [file join [file dirname [info script]] check_dcmac_rx_patterns.tcl]
run all
if {[get_value -radix unsigned /ethernet_flow_dcmac_tb/passed] != 1} {exit 1}
exit 0
