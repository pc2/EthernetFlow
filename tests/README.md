# Component tests

| Directory | Coverage |
| --- | --- |
| `rtl` | It contains Xsim testbenches and their Tcl scripts, the root Makefile exposes their run targets. |
| `hls` | It checks frame helpers and the shared benchmark kernels at both stream widths. |
| `host` | It checks the C++ API through register models. |
| `integrations/tapasco` | It checks block designs, benchmark wiring and sweep failure handling. |

Rust unit tests remain beside the library code and run through Cargo.

Deployed hardware and emulation benchmarks live under `benchmarks`.
CI commands and matrices live under `ci`.
