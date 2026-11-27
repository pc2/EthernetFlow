use ethernetflow_common::{invalid, Result, Settings};

pub const SEED: u32 = 0x1234_5678;
pub const ETHERTYPE: u32 = 0x88b5;
pub const STATUS_WORDS: usize = 32;
pub const DATA_BYTES: u32 = 128;
pub const GROUP_MAC: u64 = 0x0300_0000_0001;

pub fn mac(port: u8) -> u64 {
    0x0200_0000_0000 | u64::from(port + 1)
}

pub fn kernel_id(port: u8, receiver: bool) -> usize {
    3001 + 2 * usize::from(port) + usize::from(receiver)
}

pub fn peer(port: u8) -> u8 {
    port ^ 2
}

#[derive(Debug, Clone)]
pub struct Config {
    pub device: u32,
    pub ports: Vec<u8>,
    pub mode: String,
    pub sizes: Vec<u32>,
    pub packets: Vec<u32>,
    pub messages: Vec<u32>,
    pub iterations: u32,
    pub pause: String,
    pub settings: Settings,
    pub expect_rx_oversize: bool,
    pub rx_interval: u32,
    pub rx_delay_ms: u64,
    pub gap_frames: u32,
    pub gap_cycles: u32,
    pub idle_ms: u32,
    pub drain_idle_ms: u32,
    pub timeout_ms: u64,
    pub link_timeout_ms: u64,
    pub expect_pause: bool,
    pub expect_loss: bool,
    pub expect_oversize: bool,
    pub soak_seconds: u64,
    pub reuse_links: bool,
    pub filter_case: String,
    pub group_index: usize,
    pub recover_port: Option<u8>,
    pub check_link: bool,
    pub dry_run: bool,
    pub csv: String,
}

fn numbers(value: &str) -> Result<Vec<u32>> {
    value
        .split(',')
        .map(|part| part.parse().map_err(Into::into))
        .collect()
}

impl Config {
    pub fn parse(args: &[String]) -> Result<Self> {
        let mut config = Self {
            device: args
                .first()
                .ok_or_else(|| invalid("Specify the TLKM device identifier."))?
                .parse()?,
            ports: vec![0, 1, 2, 3],
            mode: "bidir".into(),
            sizes: vec![64, 1500, 9000],
            packets: vec![10000],
            messages: vec![0],
            iterations: 1,
            pause: "3".into(),
            settings: Settings::new(mac(0)),
            expect_rx_oversize: false,
            rx_interval: 1,
            rx_delay_ms: 0,
            gap_frames: 0,
            gap_cycles: 1024,
            idle_ms: 1000,
            drain_idle_ms: 50,
            timeout_ms: 30000,
            link_timeout_ms: 30000,
            expect_pause: false,
            expect_loss: false,
            expect_oversize: false,
            soak_seconds: 0,
            reuse_links: false,
            filter_case: "unicast".into(),
            group_index: 0,
            recover_port: None,
            check_link: false,
            dry_run: false,
            csv: "results.csv".into(),
        };
        let mut index = 1;
        while index < args.len() {
            let option = args[index].as_str();
            index += 1;
            match option {
                "--reuse-links" => {
                    config.reuse_links = true;
                    continue;
                }
                "--expect-pause" => {
                    config.expect_pause = true;
                    continue;
                }
                "--expect-loss" => {
                    config.expect_loss = true;
                    continue;
                }
                "--expect-oversize" => {
                    config.expect_oversize = true;
                    continue;
                }
                "--expect-rx-oversize" => {
                    config.expect_rx_oversize = true;
                    continue;
                }
                "--check-link" => {
                    config.check_link = true;
                    continue;
                }
                "--dry-run" => {
                    config.dry_run = true;
                    continue;
                }
                _ => {}
            }
            let value = args
                .get(index)
                .ok_or_else(|| invalid(&format!("Missing value for {option}.")))?;
            index += 1;
            match option {
                "--ports" => {
                    config.ports = numbers(value)?
                        .into_iter()
                        .map(|port| u8::try_from(port).map_err(Into::into))
                        .collect::<Result<_>>()?
                }
                "--mode" => config.mode = value.clone(),
                "--sizes" => config.sizes = numbers(value)?,
                "--packets" => config.packets = numbers(value)?,
                "--messages" => config.messages = numbers(value)?,
                "--iterations" => config.iterations = value.parse()?,
                "--soak-seconds" => config.soak_seconds = value.parse()?,
                "--filter-case" => config.filter_case = value.clone(),
                "--group-index" => config.group_index = value.parse()?,
                "--recover-port" => config.recover_port = Some(value.parse()?),
                "--pause" => {
                    config.pause = value.clone();
                    config.settings.option(option, value)?;
                }
                "--rx-interval" => config.rx_interval = value.parse()?,
                "--rx-delay-ms" => config.rx_delay_ms = value.parse()?,
                "--gap-frames" => config.gap_frames = value.parse()?,
                "--gap-cycles" => config.gap_cycles = value.parse()?,
                "--idle-timeout-ms" => config.idle_ms = value.parse()?,
                "--drain-idle-ms" => config.drain_idle_ms = value.parse()?,
                "--timeout-ms" => config.timeout_ms = value.parse()?,
                "--link-timeout-ms" => config.link_timeout_ms = value.parse()?,
                "--csv" => config.csv = value.clone(),
                _ => {
                    if !config.settings.option(option, value)? {
                        return Err(invalid(&format!("Unknown option {option}.")));
                    }
                }
            }
        }
        config.ports.sort_unstable();
        if config.ports.is_empty()
            || config.ports.windows(2).any(|pair| pair[0] == pair[1])
            || config
                .ports
                .iter()
                .any(|&port| port > 3 || !config.ports.contains(&peer(port)))
        {
            return Err(invalid(
                "Select complete cable pairs from 0,2 and 1,3 without duplicate ports.",
            ));
        }
        if !matches!(config.mode.as_str(), "unicast" | "bidir" | "latency") {
            return Err(invalid(
                "The direct topology supports unicast, bidir and latency.",
            ));
        }
        if config.sizes.iter().any(|size| !(32..=9600).contains(size))
            || config.packets.contains(&0)
            || config.iterations == 0
            || config.rx_interval == 0
            || config.idle_ms == 0
            || config.drain_idle_ms == 0
        {
            return Err(invalid(
                "Use frame sizes from 32 to 9600 and positive counts, intervals and idle timeouts.",
            ));
        }
        config.priority()?;
        config.settings.validate(32)?;
        for &port in &config.ports {
            config.port_settings(port).validate(32)?;
        }
        if !matches!(
            config.filter_case.as_str(),
            "unicast"
                | "broadcast"
                | "broadcast_drop"
                | "wrong_unicast"
                | "promiscuous"
                | "multicast_joined"
                | "multicast_missing"
                | "multicast_all"
                | "multicast_removed"
        ) {
            return Err(invalid("Unknown address filter case."));
        }
        if config.filter_case != "unicast"
            && (config.mode != "bidir"
                || config.messages != [0]
                || config.expect_loss
                || config.expect_oversize
                || config.expect_rx_oversize
                || config.expect_pause
                || config.rx_delay_ms != 0
                || config.soak_seconds != 0
                || config.check_link
                || config.recover_port.is_some())
        {
            return Err(invalid("Filter cases require bidirectional ordinary frames without other test expectations."));
        }
        if config.recover_port.is_some_and(|port| port > 3)
            || config.recover_port.is_some()
                && (!config.reuse_links
                    || config.ports != [0, 1, 2, 3]
                    || config.check_link
                    || config.soak_seconds != 0)
        {
            return Err(invalid("Recovery tests require initialized links, all four ports and a recovery port from zero through three."));
        }
        if config.messages.iter().any(|&message| message != 0) && config.sizes.contains(&32) {
            return Err(invalid(
                "Messages require frames larger than the 32 byte header.",
            ));
        }
        if config
            .rx_delay_ms
            .checked_add(u64::from(config.idle_ms))
            .is_none_or(|minimum| config.timeout_ms <= minimum)
            || config.timeout_ms <= u64::from(config.drain_idle_ms)
            || config.link_timeout_ms < 500
        {
            return Err(invalid("The host timeout must exceed receiver delay plus idle timeout and the drain idle timeout, the link timeout must be at least 500 ms."));
        }
        if config.expect_pause && (!config.settings.rx_pause || !config.settings.tx_pause)
            || config.expect_loss
                && (config.settings.rx_pause && config.settings.tx_pause
                    || config.mode == "latency"
                    || config.expect_pause)
        {
            return Err(invalid("Pause expectations require enabled pause, loss expectations require unacknowledged traffic with pause disabled."));
        }
        if (config.expect_oversize || config.expect_rx_oversize)
            && (config.mode == "latency"
                || config.messages != [0]
                || config.expect_loss
                || config.expect_pause
                || config.expect_oversize && config.expect_rx_oversize)
        {
            return Err(invalid("Oversized frame checks require unacknowledged frames without loss or pause expectations."));
        }
        if config.soak_seconds > 0
            && (config.mode != "bidir"
                || config.sizes.len() != 1
                || config.packets.len() != 1
                || config.messages != [0]
                || config.iterations != 1
                || config.rx_delay_ms != 0
                || config.expect_loss
                || config.expect_oversize
                || config.expect_rx_oversize
                || config.check_link)
        {
            return Err(invalid("Soak requires one bidirectional frame size and burst count, no messages, delayed receivers or negative expectations, and iterations set to one."));
        }
        Ok(config)
    }

    pub fn priority(&self) -> Result<Option<u8>> {
        match self.pause.as_str() {
            "off" | "global" => Ok(None),
            value => match value.parse::<u8>() {
                Ok(priority) if priority < 8 => Ok(Some(priority)),
                _ => Err(invalid(
                    "Pause must be off, global or a priority from zero to seven.",
                )),
            },
        }
    }

    pub fn drain_config(&self) -> Self {
        let mut config = self.clone();
        config.mode = "bidir".into();
        config.rx_interval = 1;
        config.rx_delay_ms = 0;
        config
    }

    pub fn source_address(&self, port: u8) -> u64 {
        self.settings.address + u64::from(port)
    }

    pub fn validate_shape(&self, shape: Shape) -> Result<()> {
        if (shape.size > self.settings.max_frame) != self.expect_oversize {
            return Err(invalid(
                "Frames must exceed the TX limit exactly when TX oversize is expected.",
            ));
        }
        if (shape.size.min(self.settings.max_frame).max(60) + 4 > self.settings.rx_max_frame)
            != self.expect_rx_oversize
        {
            return Err(invalid("Transmitted frames must exceed the native RX limit exactly when RX oversize is expected."));
        }
        Ok(())
    }

    pub fn port_settings(&self, port: u8) -> Settings {
        let mut settings = self.settings.clone();
        settings.address = self.source_address(port);
        settings
    }

    pub fn destination(&self, sender: u8) -> u64 {
        match self.filter_case.as_str() {
            "broadcast" | "broadcast_drop" => 0xffff_ffff_ffff,
            "wrong_unicast" | "promiscuous" => 0x0200_0000_ff00 | u64::from(peer(sender)),
            value if value.starts_with("multicast_") => GROUP_MAC,
            _ => self.source_address(peer(sender)),
        }
    }

    pub fn rejects_frames(&self) -> bool {
        matches!(
            self.filter_case.as_str(),
            "broadcast_drop" | "wrong_unicast" | "multicast_missing" | "multicast_removed"
        )
    }

    pub fn sends(&self, port: u8) -> bool {
        self.mode != "unicast" || port < peer(port)
    }
    pub fn receives(&self, port: u8) -> bool {
        self.sends(peer(port))
    }
    pub fn ack_mode(&self) -> u32 {
        if self.mode == "latency" {
            2
        } else {
            0
        }
    }
}

#[derive(Debug, Clone, Copy)]
pub struct Shape {
    pub size: u32,
    pub packets: u32,
    pub message_bytes: u32,
    pub message_frames: u32,
    pub last_bytes: u32,
    pub frames: u32,
}

impl Shape {
    pub fn new(size: u32, packets: u32, message_bytes: u32) -> Result<Self> {
        let (message_frames, last_bytes) = if message_bytes == 0 {
            (1, size)
        } else {
            let payload = size
                .checked_sub(32)
                .filter(|&value| value > 0)
                .ok_or_else(|| invalid("The frame has no message payload space."))?;
            (
                message_bytes.div_ceil(payload),
                (message_bytes - 1) % payload + 33,
            )
        };
        let frames = packets
            .checked_mul(message_frames)
            .ok_or_else(|| invalid("The frame count exceeds the kernel counter."))?;
        Ok(Self {
            size,
            packets,
            message_bytes,
            message_frames,
            last_bytes,
            frames,
        })
    }

    pub fn bytes(&self) -> u64 {
        u64::from(self.packets)
            * (u64::from(self.message_frames - 1) * u64::from(self.size.max(60))
                + u64::from(self.last_bytes.max(60)))
    }

    pub fn beats(&self, receive: bool) -> u64 {
        let minimum = if receive { 60 } else { 0 };
        u64::from(self.packets)
            * (u64::from(self.message_frames - 1)
                * u64::from(self.size.max(minimum).div_ceil(DATA_BYTES))
                + u64::from(self.last_bytes.max(minimum).div_ceil(DATA_BYTES)))
    }
}

pub fn pair(words: &[u32; STATUS_WORDS], offset: usize) -> u64 {
    u64::from(words[offset]) | u64::from(words[offset + 1]) << 32
}

pub fn failures(
    config: &Config,
    shape: Shape,
    port: u8,
    tx: &[u32; STATUS_WORDS],
    rx: &[u32; STATUS_WORDS],
) -> Vec<String> {
    let mut errors = Vec::new();
    if config.sends(port) {
        if tx[0] != shape.frames || pair(tx, 1) != shape.beats(false) {
            errors.push("transmit count".into());
        }
        if config.ack_mode() != 0 && (tx[11] != shape.packets || tx[12] != 0) {
            errors.push("acknowledgement count or timeout".into());
        }
    }
    if config.receives(port) {
        if rx[5..7].iter().any(|&value| value != 0)
            || rx[10] != 0
            || (!(config.expect_oversize || config.expect_rx_oversize)
                && (rx[7] != 0 || rx[8] != 0 || rx[21] != 0))
        {
            errors.push("foreign, corrupt or reordered frames".into());
        }
        if config.rejects_frames() {
            if rx[0] != 0
                || pair(rx, 1) != 0
                || pair(rx, 3) != 0
                || rx[9] != 0
                || rx[18] != 1
                || rx[19] != 0
            {
                errors.push(
                    "filtered traffic reached the receiver or its idle timeout was absent".into(),
                );
            }
        } else if config.expect_oversize || config.expect_rx_oversize {
            // DCMAC can replace bytes in the final beat of an aborted frame with an error code.
            if rx[0] != shape.frames
                || rx[21] != shape.frames
                || rx[8] != shape.frames
                || rx[7] > shape.frames
                || rx[9] != 0
                || rx[18] != 0
                || pair(rx, 3) >= shape.bytes()
            {
                errors.push("oversized frames must arrive truncated and marked".into());
            }
        } else if config.expect_loss {
            if rx[0] >= shape.frames {
                errors.push("expected frame loss was absent".into());
            }
        } else if rx[0] != shape.frames
            || rx[9] != 0
            || rx[18] != 0
            || pair(rx, 1) != shape.beats(true)
            || pair(rx, 3) != shape.bytes()
        {
            errors.push("receive count, byte count or timeout".into());
        }
        if rx[0] > 0 && rx[19] != 1 << peer(port) {
            errors.push("unexpected source port".into());
        }
    }
    errors
}

#[cfg(test)]
mod tests {
    use super::*;
    fn config(options: &[&str]) -> Result<Config> {
        Config::parse(
            &std::iter::once("0")
                .chain(options.iter().copied())
                .map(str::to_string)
                .collect::<Vec<_>>(),
        )
    }

    #[test]
    fn frame_limits_distinguish_tx_and_rx_truncation() {
        let maximum = config(&["--max-frame", "9596", "--sizes", "9596"]).unwrap();
        assert!(maximum
            .validate_shape(Shape::new(9596, 10, 0).unwrap())
            .is_ok());
        assert!(maximum
            .validate_shape(Shape::new(9597, 10, 0).unwrap())
            .is_err());
        let tx = config(&["--max-frame", "9596", "--expect-oversize"]).unwrap();
        assert!(tx.validate_shape(Shape::new(9597, 10, 0).unwrap()).is_ok());
        let rx = config(&["--rx-max-frame", "516", "--expect-rx-oversize"]).unwrap();
        assert!(rx.validate_shape(Shape::new(513, 10, 0).unwrap()).is_ok());
        assert!(rx.validate_shape(Shape::new(512, 10, 0).unwrap()).is_err());
    }

    #[test]
    fn independent_pause_settings_control_loss_expectations() {
        assert!(config(&["--rx-pause", "off", "--expect-loss"]).is_ok());
        assert!(config(&["--tx-pause", "off", "--expect-loss"]).is_ok());
        assert!(config(&["--rx-pause", "off", "--expect-pause"]).is_err());
        assert!(config(&["--pause", "global", "--expect-loss"]).is_err());
    }

    #[test]
    fn port_addresses_and_fec_follow_the_requested_settings() {
        let config = config(&["--address", "02:55:00:00:00:10", "--fec", "none"]).unwrap();
        assert_eq!(config.source_address(3), 0x0255_0000_0013);
        assert_eq!(config.destination(0), config.source_address(2));
        assert_eq!(config.port_settings(2).fec, ethernetflow_common::Fec::None);
        assert!(Config::parse(&["0".into(), "--fec".into(), "rs528".into()]).is_err());
    }

    #[test]
    fn ports_require_both_ends_of_each_cable() {
        assert!(config(&["--ports", "0"]).is_err());
        assert!(config(&["--ports", "0,0,1"]).is_err());
        assert!(config(&["--ports", "0,1"]).is_err());
        assert_eq!(config(&["--ports", "2,0"]).unwrap().ports, vec![0, 2]);
        assert_eq!(config(&["--ports", "3,1"]).unwrap().ports, vec![1, 3]);
        let unicast = config(&["--mode", "unicast"]).unwrap();
        for port in 0..4 {
            assert_eq!(unicast.sends(port), port < 2);
            assert_eq!(unicast.receives(port), port >= 2);
        }
    }

    #[test]
    fn draining_reads_all_ports_without_throttling_or_acknowledgements() {
        let config = config(&[
            "--mode",
            "latency",
            "--rx-interval",
            "64",
            "--rx-delay-ms",
            "1000",
        ])
        .unwrap();
        let drain = config.drain_config();
        assert_eq!(drain.rx_interval, 1);
        assert_eq!(drain.rx_delay_ms, 0);
        assert_eq!(drain.ack_mode(), 0);
        assert!(drain.ports.iter().all(|&port| drain.receives(port)));
        assert_eq!(drain.settings.address, config.settings.address);
    }

    #[test]
    fn drain_idle_time_fits_inside_the_host_deadline() {
        assert!(config(&["--drain-idle-ms", "0"]).is_err());
        assert!(config(&["--drain-idle-ms", "30000"]).is_err());
        assert_eq!(
            config(&["--drain-idle-ms", "100"]).unwrap().drain_idle_ms,
            100
        );
    }

    #[test]
    fn messages_include_headers_and_padding_in_receive_counts() {
        let shape = Shape::new(1500, 3, 1470).unwrap();
        assert_eq!(
            (shape.message_frames, shape.last_bytes, shape.frames),
            (2, 34, 6)
        );
        assert_eq!(shape.bytes(), 3 * (1500 + 60));
        assert_eq!(shape.beats(true), 3 * (12 + 1));
        assert!(Shape::new(64, u32::MAX, 65).is_err());
    }

    #[test]
    fn trailing_loss_fails_even_without_sequence_gaps() {
        let config = config(&["--mode", "unicast"]).unwrap();
        let mut rx = [0; STATUS_WORDS];
        rx[0] = 9;
        rx[19] = 1;
        assert!(!failures(
            &config,
            Shape::new(64, 10, 0).unwrap(),
            2,
            &[0; STATUS_WORDS],
            &rx
        )
        .is_empty());
    }

    #[test]
    fn expected_loss_does_not_accept_corrupt_frames() {
        let config = config(&["--mode", "unicast", "--pause", "off", "--expect-loss"]).unwrap();
        let mut rx = [0; STATUS_WORDS];
        rx[0] = 9;
        rx[19] = 1;
        let shape = Shape::new(64, 10, 0).unwrap();
        assert!(failures(&config, shape, 2, &[0; STATUS_WORDS], &rx).is_empty());
        rx[7] = 1;
        assert!(!failures(&config, shape, 2, &[0; STATUS_WORDS], &rx).is_empty());
    }

    #[test]
    fn filtered_frames_never_reach_the_receive_kernel() {
        for case in [
            "broadcast_drop",
            "wrong_unicast",
            "multicast_missing",
            "multicast_removed",
        ] {
            let config = config(&["--filter-case", case]).unwrap();
            let shape = Shape::new(64, 10, 0).unwrap();
            let mut tx = [0; STATUS_WORDS];
            tx[0] = 10;
            tx[1] = 10;
            let mut rx = [0; STATUS_WORDS];
            rx[18] = 1;
            assert!(failures(&config, shape, 0, &tx, &rx).is_empty());
            rx[0] = 1;
            rx[1] = 1;
            rx[3] = 64;
            rx[19] = 1 << peer(0);
            assert!(!failures(&config, shape, 0, &tx, &rx).is_empty());
        }
    }
}
