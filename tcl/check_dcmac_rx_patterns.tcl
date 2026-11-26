# Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
# SPDX-License-Identifier: MIT

# A frame occupies at least four segments and enabled segments have no gaps.
# The age saturates at four because longer frames have the same legal continuations.
proc dcmac_cycles {age remaining} {
    set age [expr {min(4, $age + 1)}]
    set result {}
    if {$remaining == 1} {
        lappend result [list $age {0}]
    } else {
        foreach tail [dcmac_cycles $age [expr {$remaining - 1}]] {
            lassign $tail next_age ends
            lappend result [list $next_age [linsert $ends 0 0]]
        }
    }
    if {$age == 4} {
        lappend result [list 0 {1}]
        if {$remaining > 1} {
            foreach tail [dcmac_cycles 0 [expr {$remaining - 1}]] {
                lassign $tail next_age ends
                lappend result [list $next_age [linsert $ends 0 1]]
            }
        }
    }
    return $result
}

for {set age 0} {$age <= 4} {incr age} {
    set inputs($age) [linsert [dcmac_cycles $age 4] 0 [list $age {}]]
}
set states [list [list 0 {}]]
set visited [dict create [lindex $states 0] 1]
set maximum 0
for {set cursor 0} {$cursor < [llength $states]} {incr cursor} {
    lassign [lindex $states $cursor] age queue
    set take [expr {[llength $queue] >= 8 ? 8 : 0}]
    for {set n 0} {$n < min(8, [llength $queue])} {incr n} {
        if {[lindex $queue $n]} {
            set take [expr {$n + 1}]
            break
        }
    }
    foreach input $inputs($age) {
        lassign $input next_age ends
        set next_queue [concat [lrange $queue $take end] $ends]
        set maximum [expr {max($maximum, [llength $next_queue])}]
        if {$maximum > 11} {error "The receive segment backlog exceeds eleven segments."}
        set state [list $next_age $next_queue]
        if {![dict exists $visited $state]} {
            dict set visited $state 1
            lappend states $state
        }
    }
}
if {$maximum != 11} {error "The receive segment model did not reach its worst case."}
puts "PASS: DCMAC receive backlog bound is $maximum segments across [llength $states] reachable framing states"
