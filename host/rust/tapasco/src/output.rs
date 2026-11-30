use crate::{hardware::Status, terminal, Settings, COUNTER_LAYOUT};

pub fn status(port: u8, state: &Status) -> String {
    let mut fields = vec![
        ("Physical port", port.to_string()),
        ("DCMAC", state.core.to_string()),
        ("Native port", state.native_port.to_string()),
        ("Control", format!("{:#04x}", state.control)),
        ("Status", format!("{:#010x}", state.status)),
        ("FIFO", format!("{:#04x}", state.fifo)),
        ("RX ready", state.aligned.to_string()),
        ("RX PHY", format!("{:#010x}", state.rx_phy)),
        ("TX MAC", format!("{:#010x}", state.tx_mac)),
        ("FEC", state.fec.to_string()),
        ("RX FEC", format!("{:#010x}", state.rx_fec)),
        ("Maximum frame bytes", state.max_frame.to_string()),
    ];
    fields.extend(
        COUNTER_LAYOUT
            .iter()
            .zip(&state.counters)
            .map(|((name, _, _), value)| (*name, value.to_string())),
    );
    terminal::fields(fields)
}

pub fn settings(settings: &Settings) -> String {
    terminal::fields([
        ("Source MAC", format!("{:012x}", settings.address)),
        (
            "Multicast groups",
            settings
                .groups
                .iter()
                .map(|mac| format!("{mac:012x}"))
                .collect::<Vec<_>>()
                .join(", "),
        ),
        ("Broadcast", settings.broadcast.to_string()),
        ("All groups", settings.all_groups.to_string()),
        ("Filter", settings.filter.to_string()),
        ("FEC", settings.fec.to_string()),
        (
            "Pause priority",
            settings
                .pause_priority
                .map_or_else(|| "global".into(), |value| value.to_string()),
        ),
        ("RX pause", settings.rx_pause.to_string()),
        ("TX pause", settings.tx_pause.to_string()),
        ("Pause quanta", settings.pause_quanta.to_string()),
        ("Pause refresh", settings.pause_refresh.to_string()),
        ("TX maximum frame bytes", settings.max_frame.to_string()),
        ("RX maximum frame bytes", settings.rx_max_frame.to_string()),
    ])
}
