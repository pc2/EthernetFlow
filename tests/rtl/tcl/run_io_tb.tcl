set result [get_objects -r *passed*]
run all
if {[catch {get_value -radix unsigned $result} passed] || $passed != 1} {exit 1}
exit 0
