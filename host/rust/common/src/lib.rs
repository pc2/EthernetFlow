// Copyright (c) 2026 Gerrit Pape.
// SPDX-License-Identifier: MIT

use std::error::Error;
use std::io;

pub mod settings;
pub mod terminal;
pub use settings::{Fec, Settings};

pub type Result<T> = std::result::Result<T, Box<dyn Error>>;
pub const CONTROL: usize = 0x24;
pub const RESET: usize = 0x10;
pub const STATUS: usize = 0x20;
pub const COUNTERS: usize = 0x400;
const PAUSE_DESTINATION: u64 = 0x0180_c200_0001;

pub fn invalid(message: &str) -> Box<dyn Error> {
    io::Error::new(io::ErrorKind::InvalidInput, message).into()
}

pub trait Registers {
    fn read(&self, offset: usize) -> Result<u32>;
    fn write(&mut self, offset: usize, value: u32) -> Result<()>;

    fn update(&mut self, offset: usize, mask: u32, value: u32) -> Result<()> {
        self.write(offset, (self.read(offset)? & !mask) | (value & mask))
    }

    fn address(&mut self, offset: usize, value: u64) -> Result<()> {
        self.write(offset, value as u32)?;
        self.write(offset + 4, (value >> 32) as u32)
    }

    fn counter(&self, word: usize, wide: bool) -> Result<u64> {
        let offset = COUNTERS + 4 * word;
        if !wide {
            return Ok(self.read(offset)? as u64);
        }
        for _ in 0..16 {
            let high = self.read(offset + 4)?;
            let low = self.read(offset)?;
            if high == self.read(offset + 4)? {
                return Ok((u64::from(high) << 32) | u64::from(low));
            }
        }
        Err(invalid("The counter changed repeatedly during its read."))
    }
}

pub fn parse_mac(text: &str) -> Result<u64> {
    let value = parse_address(text)?;
    if value == 0 || value & (1 << 40) != 0 {
        return Err(invalid(
            "The source MAC address must be nonzero and unicast.",
        ));
    }
    Ok(value)
}

pub fn parse_address(text: &str) -> Result<u64> {
    let parts: Vec<_> = text.split(':').collect();
    if parts.len() != 6 || parts.iter().any(|part| part.len() != 2) {
        return Err(invalid("Use a MAC address with six hexadecimal octets."));
    }
    let mut value = 0;
    for part in parts {
        value = (value << 8) | u64::from(u8::from_str_radix(part, 16)?);
    }
    Ok(value)
}

pub fn identify(common: &impl Registers) -> Result<(u32, usize)> {
    let id = common.read(0)?;
    if id != 0x4546_4c57 {
        return Err(invalid(&format!(
            "EthernetFlow identification read returned {id:#010x}, expected 0x45464c57."
        )));
    }
    let version = common.read(4)?;
    if version != 2 {
        return Err(invalid(&format!(
            "EthernetFlow register version read returned {version:#010x}, expected 0x00000002."
        )));
    }
    if common.read(8)? != 0x0480_0c82 || common.read(0x0c)? != 0x0020_0000 {
        return Err(invalid(
            "The DCMAC stream format or counter layout is unsupported.",
        ));
    }
    let backend = common.read(0x48)?;
    let core = backend >> 8;
    let port = backend & 255;
    if core > 1 || !matches!(port, 0 | 2) {
        return Err(invalid("The native DCMAC port mapping is unsupported."));
    }
    Ok((core, 0x1000 + port as usize * 0x1000))
}

pub fn check_fcs(native: &impl Registers, base: usize) -> Result<()> {
    if native.read(base)? & 1 != 1 || native.read(base + 4)? & 6 != 2 {
        return Err(invalid(
            "DCMAC must insert TX FCS and remove and check RX FCS at startup.",
        ));
    }
    Ok(())
}

// The caller holds this EthernetFlow port in reset while configuring its native MAC.
// Every native configuration write belongs to this port.
pub fn configure(
    common: &mut impl Registers,
    native: &mut impl Registers,
    base: usize,
    mac: u64,
    priority: Option<u8>,
) -> Result<u32> {
    if priority.is_some_and(|value| value > 7) || mac == 0 || mac >> 48 != 0 || mac & (1 << 40) != 0
    {
        return Err(invalid("The MAC address or pause priority is invalid."));
    }
    check_fcs(native, base)?;
    let timing = common.read(0x28)?;
    let quanta = timing & 0xffff;
    let refresh = timing >> 16;
    if refresh == 0 || refresh >= quanta {
        return Err(invalid(
            "Pause refresh must be positive and smaller than pause quanta.",
        ));
    }
    let frame = common.read(0x44)?;
    if !(64..=9596).contains(&frame) {
        return Err(invalid(
            "The maximum frame must fit the 9600 byte receive reserve including FCS.",
        ));
    }
    native.update(base + 4, 0x3fff_0000, 9600 << 16)?;
    native.write(base + 0x60, refresh)?;
    for offset in [0x64, 0x68, 0x6c, 0x70] {
        native.write(base + offset, quanta | (quanta << 16))?;
    }
    native.write(base + 0x74, quanta)?;
    for offset in [0x78, 0x88] {
        native.address(base + offset, PAUSE_DESTINATION)?;
        native.address(base + offset + 8, mac)?;
    }
    native.write(base + 0x98, 0x0001_8808)?;
    native.write(base + 0x9c, 0x0101_8808)?;
    native.write(base + 0xb0, 0x0101_8808)?;
    native.write(base + 0xb4, 0x0001_8808)?;
    native.write(base + 0xb8, 0x8808_8808)?;
    native.write(base + 0xbc, 0x0101_0101)?;
    native.write(base + 0xc0, 0x0001_0001)?;
    native.address(base + 0xcc, PAUSE_DESTINATION)?;
    // Control classification must pass before pause classification, both require address, EtherType and opcode matches.
    let global_control = (1 << 0) | (1 << 6) | (1 << 9) | (1 << 10);
    let priority_control = (1 << 1) | (1 << 11) | (1 << 14) | (1 << 15);
    let global_pause = (1 << 2) | (1 << 16) | (1 << 19) | (1 << 20);
    let priority_pause = (1 << 3) | (1 << 21) | (1 << 24) | (1 << 25);
    // The shared acknowledgement interface starts the timer after transmission drains.
    native.write(
        base + 0xac,
        global_control | priority_control | global_pause | priority_pause | (1 << 4),
    )?;
    common.address(0x104, mac)?;
    common.write(0x100, 3)?;
    let control = 0x0c | priority.map_or(0, |value| 0x80 | (u32::from(value) << 4));
    common.write(CONTROL, control)?;
    Ok(control)
}

pub const COUNTER_LAYOUT: &[(&str, usize, bool)] = &[
    ("application_tx_frames", 0, true),
    ("application_rx_frames", 2, true),
    ("application_tx_wait_cycles", 4, true),
    ("tx_fifo_high_beats", 6, false),
    ("tx_oversize_frames", 7, false),
    ("application_rx_error_frames", 8, false),
    ("tx_foreign_source_frames", 9, false),
    ("mac_tx_frames", 10, true),
    ("mac_rx_frames", 12, true),
    ("rx_dropped_frames", 14, true),
    ("rx_filtered_frames", 16, true),
    ("rx_cut_frames", 18, false),
    ("rx_fifo_high_beats", 19, false),
    ("pause_requests", 20, false),
    ("tx_pauses", 21, false),
    ("tx_paused_cycles", 22, true),
    ("pause_inflight_max_beats", 24, false),
    ("mac_tx_payload_bytes", 25, true),
    ("mac_rx_payload_bytes", 27, true),
];

#[cfg(test)]
mod tests {
    use super::*;
    struct Memory(Vec<u32>);
    impl Registers for Memory {
        fn read(&self, offset: usize) -> Result<u32> {
            Ok(self.0[offset / 4])
        }
        fn write(&mut self, offset: usize, value: u32) -> Result<()> {
            self.0[offset / 4] = value;
            Ok(())
        }
    }

    #[test]
    fn pause_configuration_uses_only_the_selected_native_port() {
        for priority in [None, Some(3)] {
            let mut common = Memory(vec![0; 1024]);
            common.write(0x28, 0x7fff_ffff).unwrap();
            common.write(0x44, 9216).unwrap();
            let mut native = Memory(vec![0xa5a5_a5a5; 65536]);
            let base = 0x3000;
            native.write(base, 1).unwrap();
            native.write(base + 4, 2).unwrap();
            let control = configure(
                &mut common,
                &mut native,
                base,
                parse_mac("02:12:34:56:78:9a").unwrap(),
                priority,
            )
            .unwrap();
            assert_eq!(control, if priority.is_some() { 0xbc } else { 0x0c });
            assert_eq!(native.read(base + 0x80).unwrap(), 0x3456_789a);
            assert_eq!(native.read(base + 0x84).unwrap(), 0x0212);
            assert_eq!(native.read(base + 0x68).unwrap(), 0xffff_ffff);
            assert_eq!(native.read(base + 0xac).unwrap(), 0x0339_ce5f);
            assert_eq!(native.read(base + 0x9c).unwrap(), 0x0101_8808);
            assert_eq!(native.read(base + 0xb8).unwrap(), 0x8808_8808);
            assert_eq!(native.read(base + 0xbc).unwrap(), 0x0101_0101);
            assert_eq!(native.read(base + 0xc0).unwrap(), 0x0001_0001);
            assert!(native.0[..base / 4]
                .iter()
                .all(|value| *value == 0xa5a5_a5a5));
            assert!(native.0[(base + 0x100) / 4..]
                .iter()
                .all(|value| *value == 0xa5a5_a5a5));
        }
    }

    #[test]
    fn source_addresses_must_be_nonzero_unicast() {
        assert!(parse_mac("00:00:00:00:00:00").is_err());
        assert!(parse_mac("01:80:c2:00:00:01").is_err());
        assert!(parse_mac("2:00:00:00:00:01").is_err());
        assert_eq!(parse_mac("02:00:00:00:00:01").unwrap(), 0x0200_0000_0001);
    }
}
