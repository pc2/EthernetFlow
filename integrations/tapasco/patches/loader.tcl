# Copyright (c) 2026 Gerrit Pape (gerrit.pape@uni-paderborn.de)
# SPDX-License-Identifier: MIT

if {[::tapasco::is_feature_enabled ETHERNETFLOW]} {
    set ethernetflow_source [file normalize [::tapasco::get_feature_option ETHERNETFLOW source]]
    source [file join $ethernetflow_source integrations tapasco ethernetflow.tcl]
    if {[::tapasco::get_feature_option ETHERNETFLOW benchmark false]} {
        source [file join $ethernetflow_source integrations tapasco benchmark.tcl]
    }
}
