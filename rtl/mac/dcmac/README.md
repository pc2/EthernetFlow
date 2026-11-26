# DCMAC RTL

The [main README](../../../README.md#dcmac-design) defines legal framing, conversion storage, FIFO limits, flow control and reset sequencing.
The [register map](../../../README.md#dcmac-version-two) defines the common host interface.
The [TaPaSCo integration](../../../integrations/tapasco/README.md) provides platform wiring and the Rust host.

| Module | Role |
| --- | --- |
| `ethernet_flow_dcmac_rx.sv` | It assembles native receive segments into 1024 bit AXI beats. |
| `ethernet_flow_dcmac_tx.sv` | It serializes AXI beats and drains active transfers before acknowledging pause. |
| `ethernet_flow_dcmac_pause.sv` | It routes shared native pause requests and acknowledgements between ports. |
| `ethernet_flow_dcmac_monitor.sv` | It counts accepted native frames, bytes and pause activity. |
| `ethernet_flow_dcmac_port.sv` | It combines the adapters with shared FIFOs, filtering, guards, monitoring and registers. |
| `ethernet_flow_dcmac_port_bd.v`, `ethernet_flow_dcmac_pause_bd.v` | They expose the modules to Vivado block designs. |

The [testbench targets](../../../README.md#repository-testbenches-and-ci) cover legal segment patterns, receive backlog, independent clocks, stalls, pause routing and complete port behavior.
