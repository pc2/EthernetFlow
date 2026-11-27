run all
if {[get_value -radix unsigned /ethernet_flow_dcmac_pause_tb/passed] != 1} {exit 1}
exit 0
