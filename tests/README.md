# Component tests

`rtl` contains Xsim testbenches and their Tcl scripts.
The root Makefile exposes their run targets.
`hls` checks frame helpers and the shared benchmark kernels at both stream widths.
`host` checks the C++ API through register models.
Rust unit tests remain beside the library code and run through Cargo.
`integrations/tapasco` checks block designs, benchmark wiring and sweep failure handling.

Deployed hardware and emulation benchmarks live under `benchmarks`.
CI commands and matrices live under `ci`.
