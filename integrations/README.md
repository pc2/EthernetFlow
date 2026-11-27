# Hardware integrations

These directories contain toolflow adapters and platform requirements.

| Integration | Responsibility |
| --- | --- |
| [Vitis](vitis/README.md) | It packages EthernetFlow as kernels for hardware and emulation. |
| [TaPaSCo](tapasco/README.md) | It connects the shared RTL to the V80 platform through a plugin. |

[Host runtimes](../host/README.md) provide device access separately.
[Benchmark device designs](../benchmarks/README.md) add traffic kernels to those integrations.
