# Register map

## CMAC version one

| Address | Register | Content |
| --- | --- | --- |
| `0x000` | id | It reads `0x45464c57`, the characters EFLW. |
| `0x004` | version | It identifies register and counter layout version 1. |
| `0x008` | mac | It reports the MAC kind, line rate, stream width and supported FEC modes. |
| `0x00c` | layout | It reports PCS lanes, FEC lanes and counter words. |
| `0x010` | reset | Bit 0 holds the core in reset, writing bit 1 restores every build default. |
| `0x014` | counter reset | Bit 0 clears every counter. |
| `0x018` | configuration | It reports FIFO depths, emulation mode, pause class, filter groups and reset FEC. |
| `0x01c` | fifo thresholds | It reports RX FIFO pause request and release thresholds in beats. |
| `0x020` | link status | It reports receiver state, faults, reset completion, GT power, enables, pause and FEC state. |
| `0x024` | control | It controls loopback, received and requested pause, priority and PFC. |
| `0x028` | pause timing | It sets pause quanta and refresh. |
| `0x02c` | fifo status | It reports FIFO threshold flags. |
| `0x030` | drp command | Bits 9:0 select the CMAC attribute, bit 16 selects writing, any write starts an access. |
| `0x034` | drp write data | Bits 15:0 supply the next write value. |
| `0x038` | drp status | Bits 15:0 contain the last read value, bit 31 indicates busy. |
| `0x03c` | drp reset | Bit 0 holds the CMAC in DRP reset while attributes change. |
| `0x040` | fec | It selects `0` for none, `1` for RS528 or `2` for RS544, the MAC applies it on core reset. |
| `0x044` | max frame | It sets the transmit limit excluding FCS. |
| `0x100` | filter | It controls filtering, broadcast acceptance and acceptance of all groups. |
| `0x104` | own address | The low word holds the last four address bytes and the high word holds the first two. |
| `0x110` | group table | Each entry uses the own address layout, bit 31 of its high word marks it valid. |
| `0x400` | counters | It contains 185 words, defined by [`CounterWord`](../host/cpp/common/EthernetFlow.hpp). |

The CMAC simulation model and the C++ host use addresses 0x18 to 0x1a for `CTL_TX_DA_PPP`.

## DCMAC version two

DCMAC uses the same common register addresses with the differences below.
Native MAC control and PCS, FEC and MAC statistics occupy a separate aperture shared by the ports of each DCMAC.
Native fields follow the register workbook linked from the [DCMAC 2.5 register space](https://docs.amd.com/r/2.5-English/pg369-dcmac/Register-Space).

| Address | Meaning |
| --- | --- |
| `0x004` | The register version is two. |
| `0x008` | The MAC kind is two, the line rate is 200G and the application width is 1024 bits. |
| `0x00c` | The common counter bank contains 32 words, native lane statistics use the separate aperture. |
| `0x010` | Bit zero resets this EthernetFlow port and flushes its native channels. |
| `0x020` | Bits 14 through 18 report transmit enable, honored pause, outgoing pause request, received stop request and drained transmitter. |
| `0x024` | Bit zero enables transmission, reset leaves it disabled, bits two through seven retain the pause controls. |
| `0x030` to `0x03c` | The CMAC DRP interface is inactive, loopback control is also inactive. |
| `0x040` | The value is the RS544 build default, actual FEC configuration must be read from the native DCMAC mode registers. |
| `0x048` | Bits 7:0 identify the native port, bits 15:8 identify the shared MAC core. |
| `0x04c` | Bit zero advertises host control of the GT receive reset. |
| `0x050` | Bit zero holds the physical port's GT receive datapaths in reset when the capability is present. |
| `0x054` | Bits 3:0 report receive reset completion, bits 7:4 report transmit reset completion. |

The common counters occupy 32 words starting at 0x400, with lower words first for 64 bit values.

| Word | Width | Meaning |
| --- | --- | --- |
| 0 | 64 | It counts application transmitted frames. |
| 2 | 64 | It counts application received frames. |
| 4 | 64 | It counts application transmit wait cycles. |
| 6 | 32 | It records transmit FIFO maximum occupancy in beats. |
| 7 | 32 | It counts oversized transmitted frames. |
| 8 | 32 | It counts application received frames marked with an error. |
| 9 | 32 | It counts transmitted frames with a foreign source address. |
| 10 | 64 | It counts native transmitted frames. |
| 12 | 64 | It counts native received frames. |
| 14 | 64 | It counts dropped received frames. |
| 16 | 64 | It counts filtered received frames. |
| 18 | 32 | It counts cut received frames. |
| 19 | 32 | It records receive FIFO maximum occupancy in beats. |
| 20 | 32 | It counts outgoing pause requests. |
| 21 | 32 | It counts honored receive pauses. |
| 22 | 64 | It counts transmit cycles spent paused. |
| 24 | 32 | It records maximum received beats during an outgoing pause request. |
| 25 | 64 | It counts native transmitted bytes excluding FCS. |
| 27 | 64 | It counts native received bytes excluding FCS. |
| 29 to 31 | 32 | These words are reserved. |

MAC counters cross as coherent snapshots, individual host reads do not freeze the entire counter bank.
The maximum received beats during a pause request measures traffic throughout the asserted request, it does not directly measure peer reaction latency.
Native PCS, FEC and MAC statistics remain in the separate DCMAC aperture.

## C++ shared core bindings

`MacCore` owns a native MAC register aperture, `MacPort` binds a native port to that shared core.
The optional third constructor argument of `EthernetFlow` accepts a `MacPort`, `mac_port()` returns that binding.
The physical port remains the second constructor argument, it is independent of the native port number.

Calls sharing a core must be serialized, shared core resets require coordination across all its ports.
Releasing a binding never resets the shared core.

Define `ETHERNET_FLOW_NO_XRT` consistently throughout a program to use custom register transports without XRT headers or libraries.

The following bindings describe the two connectors on the second DCMAC of the V80 integration.
The native transport is supplied by the platform runtime.

```cpp
auto core = std::make_shared<ethernet_flow::MacCore>(
    ethernet_flow::MacKind::dcmac, 1, std::move(native_registers));
auto port2 = ethernet_flow::MacPort::from_backend_info(core, 0x102);
auto port3 = ethernet_flow::MacPort::from_backend_info(core, 0x100);
```

Read these binding values from each port's common register at `0x048`, connector order does not determine native port order.

These types prepare shared ownership for DCMAC, the C++ controller still accepts only register version one.
Native DCMAC configuration and version two status and counter decoding are required before constructing a working C++ DCMAC controller.

The [TaPaSCo Rust host](../host/rust/tapasco/README.md) provides the working DCMAC controller with corresponding settings, link, filter and counter operations.
The host backends share configuration concepts, their register versions and native MAC control remain distinct.

