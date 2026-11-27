if {[::tapasco::is_feature_enabled ETHERNETFLOW_BENCHMARK]} {
    if {![::tapasco::is_feature_enabled ETHERNETFLOW]} {
        error "ETHERNETFLOW_BENCHMARK requires the ETHERNETFLOW feature."
    }
    # The base plugin must register its implementation callbacks before the benchmark reports.
    proc ::platform::load_ethernetflow_benchmark {} {
        set root [file normalize [::tapasco::get_feature_option ETHERNETFLOW source]]
        source [file join $root benchmarks images tapasco benchmark.tcl]
    }
    ::tapasco::register_plugin ::platform::load_ethernetflow_benchmark post-init
}
