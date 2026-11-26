// Copyright (c) 2026 Gerrit Pape.
// SPDX-License-Identifier: MIT

use crate::{check_fcs, configure, identify, invalid, Registers, Result, CONTROL, RESET, STATUS};
use std::fmt;
use std::str::FromStr;

pub const RX_RESERVE: u32 = 9600;
pub const MAX_FRAME: u32 = RX_RESERVE - 4;
pub const AXIS_TAF_BP_THRESH: usize = 0x034;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Fec {
    None,
    Rs544,
}

impl FromStr for Fec {
    type Err = Box<dyn std::error::Error>;
    fn from_str(value: &str) -> Result<Self> {
        match value {
            "none" => Ok(Self::None),
            "rs544" => Ok(Self::Rs544),
            _ => Err(invalid("FEC must be none or rs544 for the 200G ports.")),
        }
    }
}

impl fmt::Display for Fec {
    fn fmt(&self, out: &mut fmt::Formatter<'_>) -> fmt::Result {
        out.write_str(match self {
            Self::None => "none",
            Self::Rs544 => "rs544",
        })
    }
}

impl Fec {
    fn native(self) -> u32 {
        match self {
            Self::None => 0,
            Self::Rs544 => 8,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Settings {
    pub address: u64,
    pub groups: Vec<u64>,
    pub broadcast: bool,
    pub all_groups: bool,
    pub filter: bool,
    pub fec: Fec,
    pub pause_priority: Option<u8>,
    pub rx_pause: bool,
    pub tx_pause: bool,
    pub pause_quanta: u16,
    pub pause_refresh: u16,
    // Frame sizes exclude FCS on TX and include FCS at the native RX limit.
    pub max_frame: u32,
    pub rx_max_frame: u32,
}

impl Settings {
    pub fn option(&mut self, option: &str, value: &str) -> Result<bool> {
        let enabled = |value: &str| -> Result<bool> {
            match value {
                "on" => Ok(true),
                "off" => Ok(false),
                _ => Err(invalid("Use on or off.")),
            }
        };
        match option {
            "--address" => self.address = crate::parse_mac(value)?,
            "--fec" => self.fec = value.parse()?,
            "--pause" => {
                self.rx_pause = value != "off";
                self.tx_pause = value != "off";
                self.pause_priority = match value {
                    "off" | "global" => None,
                    _ => Some(value.parse()?),
                };
            }
            "--rx-pause" => self.rx_pause = enabled(value)?,
            "--tx-pause" => self.tx_pause = enabled(value)?,
            "--pause-quanta" => self.pause_quanta = value.parse()?,
            "--pause-refresh" => self.pause_refresh = value.parse()?,
            "--max-frame" => self.max_frame = value.parse()?,
            "--rx-max-frame" => self.rx_max_frame = value.parse()?,
            "--filter" => self.filter = enabled(value)?,
            "--broadcast" => self.broadcast = enabled(value)?,
            "--all-groups" => self.all_groups = enabled(value)?,
            "--groups" => {
                self.groups = if value == "none" {
                    Vec::new()
                } else {
                    value
                        .split(',')
                        .map(crate::parse_address)
                        .collect::<Result<_>>()?
                }
            }
            _ => return Ok(false),
        }
        Ok(true)
    }

    pub fn new(address: u64) -> Self {
        Self {
            address,
            groups: Vec::new(),
            broadcast: true,
            all_groups: false,
            filter: true,
            fec: Fec::Rs544,
            pause_priority: Some(3),
            rx_pause: true,
            tx_pause: true,
            pause_quanta: 65535,
            pause_refresh: 32767,
            max_frame: 9216,
            rx_max_frame: RX_RESERVE,
        }
    }

    pub fn validate(&self, group_count: usize) -> Result<()> {
        if self.address == 0 || self.address >> 48 != 0 || self.address & (1 << 40) != 0 {
            return Err(invalid("The source address must be a nonzero unicast MAC."));
        }
        if self.pause_priority.is_some_and(|priority| priority > 7)
            || self.pause_refresh == 0
            || self.pause_refresh >= self.pause_quanta
        {
            return Err(invalid(
                "Use global pause or priority zero through seven and 0 < refresh < quanta.",
            ));
        }
        if !(64..=MAX_FRAME).contains(&self.max_frame)
            || !(177..=RX_RESERVE).contains(&self.rx_max_frame)
        {
            return Err(invalid("TX frames must be 64 to 9596 bytes excluding FCS, the RX limit must be 177 to 9600 bytes including FCS."));
        }
        if self.groups.len() > group_count
            || self.groups.iter().enumerate().any(|(index, group)| {
                *group >> 48 != 0
                    || group & (1 << 40) == 0
                    || *group == 0xffff_ffff_ffff
                    || self.groups[..index].contains(group)
            })
        {
            return Err(invalid("Multicast memberships must be unique multicast addresses within the hardware table capacity."));
        }
        Ok(())
    }

    pub fn control(&self) -> u32 {
        (u32::from(self.rx_pause) << 2)
            | (u32::from(self.tx_pause) << 3)
            | self
                .pause_priority
                .map_or(0, |priority| 0x80 | (u32::from(priority) << 4))
    }
}

pub fn fec(native: &impl Registers, base: usize) -> Result<Fec> {
    let tx = (native.read(base + 0x40)? >> 16) & 31;
    let rx = (native.read(base + 0x44)? >> 16) & 31;
    match (tx, rx) {
        (0, 0) => Ok(Fec::None),
        (8, 8) => Ok(Fec::Rs544),
        _ => Err(invalid(
            "Native TX and RX must use the same supported FEC mode.",
        )),
    }
}

pub fn aligned(native: &impl Registers, base: usize) -> Result<bool> {
    Ok(native.read(base + 0xc04)? & 5 == 5
        && (fec(native, base)? == Fec::None || native.read(base + 0xc38)? & 3 == 1))
}

pub fn group_count(common: &impl Registers) -> Result<usize> {
    Ok(((common.read(0x18)? >> 17) & 127) as usize)
}

pub fn check_native(native: &impl Registers, base: usize) -> Result<()> {
    check_backpressure(native)?;
    check_port(native, base)
}

fn check_backpressure(native: &impl Registers) -> Result<()> {
    let threshold = native.read(AXIS_TAF_BP_THRESH)?;
    if threshold != 0 {
        return Err(invalid(&format!(
            "Native AXIS_TAF_BP_THRESH at 0x034 is {threshold:#010x}, TREADY requires zero. Stop every transmitter on this DCMAC and run prepare-core."
        )));
    }
    Ok(())
}

// The caller supplies every EthernetFlow port on this core under exclusive device access.
pub fn prepare_core(native: &mut impl Registers, ports: &[impl Registers]) -> Result<Option<u32>> {
    let previous = native.read(AXIS_TAF_BP_THRESH)?;
    if previous == 0 {
        return Ok(None);
    }
    let first = ports
        .first()
        .ok_or_else(|| invalid("The DCMAC has no mapped EthernetFlow ports."))?;
    let core = identify(first)?.0;
    for common in ports {
        let (mapped_core, base) = identify(common)?;
        if mapped_core != core {
            return Err(invalid(
                "Shared core configuration requires ports on the same DCMAC.",
            ));
        }
        check_port(native, base)?;
        if common.read(CONTROL)? & 1 != 0
            || common.read(STATUS)? & ((1 << 18) | (1 << 14)) != 1 << 18
        {
            return Err(invalid(
                "Stop every EthernetFlow transmitter on this DCMAC before running prepare-core.",
            ));
        }
    }
    // The serializers are stopped, allow the native transmit pipeline to drain.
    std::thread::sleep(std::time::Duration::from_millis(1));
    native.write(AXIS_TAF_BP_THRESH, 0)?;
    check_backpressure(native)?;
    Ok(Some(previous))
}

fn check_port(native: &impl Registers, base: usize) -> Result<()> {
    if !matches!(base, 0x1000 | 0x3000) {
        return Err(invalid("The image exposes native 200G ports zero and two."));
    }
    check_fcs(native, base)?;
    let tx = native.read(base + 0x40)?;
    let rx = native.read(base + 0x44)?;
    let rate_mask = if base == 0x1000 { 3 } else { 1 };
    if native.read(4)? & 0x11 != 0
        || tx & rate_mask != 1
        || rx & rate_mask != 1
        || tx & (1 << 21) != 0
        || rx & ((1 << 21) | (1 << 22) | (1 << 23) | (1 << 24) | (1 << 25) | (1 << 27)) != 0
    {
        return Err(invalid("Runtime settings require the coupled 200G datapath with internal alignment and normal transcoding."));
    }
    fec(native, base)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeMap;

    #[derive(Default)]
    struct Memory {
        words: BTreeMap<usize, u32>,
        writes: Vec<(usize, u32)>,
        ignore_writes: bool,
    }

    impl Registers for Memory {
        fn read(&self, offset: usize) -> Result<u32> {
            Ok(*self.words.get(&offset).unwrap_or(&0))
        }
        fn write(&mut self, offset: usize, value: u32) -> Result<()> {
            if !self.ignore_writes {
                self.words.insert(offset, value);
            }
            self.writes.push((offset, value));
            Ok(())
        }
    }

    fn registers(base: usize) -> (Memory, Memory) {
        let mut common = Memory::default();
        common.words.insert(0, 0x4546_4c57);
        common.words.insert(4, 2);
        common.words.insert(8, 0x0480_0c82);
        common.words.insert(0xc, 0x0020_0000);
        common.words.insert(0x48, (base / 0x1000 - 1) as u32);
        common.words.insert(RESET, 1);
        common.words.insert(0x18, 32 << 17);
        let mut native = Memory::default();
        native.words.insert(base, 1);
        native.words.insert(base + 4, 2);
        native.words.insert(base + 0x40, 0x0008_0a01);
        native.words.insert(base + 0x44, 0x0008_1801);
        for channel in [base, base + 0x1000] {
            native.words.insert(channel + 0xf0, 2);
            native.words.insert(channel + 0xf8, 2);
        }
        (common, native)
    }

    #[test]
    fn shared_core_configuration_requires_every_transmitter_to_be_stopped() {
        let (first, mut native) = registers(0x1000);
        let (second, other) = registers(0x3000);
        native.words.extend(other.words);
        native.words.insert(AXIS_TAF_BP_THRESH, 0x3f);
        let mut ports = [first, second];
        for common in &mut ports {
            common.words.insert(RESET, 0);
            common.words.insert(STATUS, 1 << 18);
        }
        for index in 0..ports.len() {
            for (control, status) in [(1, 1 << 18), (0, 0), (0, (1 << 18) | (1 << 14))] {
                ports[index].words.insert(CONTROL, control);
                ports[index].words.insert(STATUS, status);
                assert!(prepare_core(&mut native, &ports).is_err());
                assert!(native.writes.is_empty());
            }
            ports[index].words.insert(CONTROL, 0);
            ports[index].words.insert(STATUS, 1 << 18);
        }
        assert_eq!(prepare_core(&mut native, &ports).unwrap(), Some(0x3f));
        assert_eq!(native.writes, [(AXIS_TAF_BP_THRESH, 0)]);
        for common in &mut ports {
            common.words.insert(CONTROL, 1);
        }
        assert_eq!(prepare_core(&mut native, &ports).unwrap(), None);
        assert_eq!(native.writes.len(), 1);
        assert!(ports.iter().all(|common| common.writes.is_empty()));
    }

    #[test]
    fn shared_core_configuration_checks_native_readback() {
        let (mut common, mut native) = registers(0x1000);
        common.words.insert(RESET, 0);
        common.words.insert(STATUS, 1 << 18);
        native.words.insert(AXIS_TAF_BP_THRESH, 0x3f);
        native.ignore_writes = true;
        let error = prepare_core(&mut native, &[common])
            .unwrap_err()
            .to_string();
        assert!(error.contains("0x0000003f"));
        assert_eq!(native.writes, [(AXIS_TAF_BP_THRESH, 0)]);
    }

    #[test]
    fn runtime_settings_roundtrip_without_writing_another_native_port() {
        for base in [0x1000, 0x3000] {
            let (mut common, mut native) = registers(base);
            for fec_mode in [Fec::None, Fec::Rs544] {
                for priority in [None, Some(0), Some(3), Some(7)] {
                    for (tx, rx) in [(false, false), (false, true), (true, false), (true, true)] {
                        let mut settings = Settings::new(0x0255_1234_5678);
                        settings.fec = fec_mode;
                        settings.pause_priority = priority;
                        settings.tx_pause = tx;
                        settings.rx_pause = rx;
                        settings.pause_quanta = 4096;
                        settings.pause_refresh = 1024;
                        settings.max_frame = MAX_FRAME;
                        settings.rx_max_frame = RX_RESERVE;
                        settings.groups = vec![0x0300_0000_0001, 0x0300_0000_0042];
                        settings.broadcast = false;
                        write(&mut common, &mut native, base, &settings).unwrap();
                        assert_eq!(read(&common, &native, base).unwrap(), settings);
                        assert_eq!(native.read(base + 0x40).unwrap() & !(31 << 16), 0xa01);
                        assert_eq!(native.read(base + 0x44).unwrap() & !(31 << 16), 0x1801);
                        assert_eq!(common.read(CONTROL).unwrap() & 1, 0);
                        assert!(native
                            .writes
                            .iter()
                            .all(|&(offset, _)| (base..base + 0x100).contains(&offset)));
                    }
                }
            }
        }
    }

    #[test]
    fn invalid_configuration_does_not_write_registers() {
        let base = 0x1000;
        let (mut common, mut native) = registers(base);
        let mut settings = Settings::new(0x0200_0000_0001);
        for limit in [0, 63, MAX_FRAME + 1, u32::MAX] {
            settings.max_frame = limit;
            assert!(write(&mut common, &mut native, base, &settings).is_err());
        }
        settings.max_frame = MAX_FRAME;
        settings.pause_refresh = settings.pause_quanta;
        assert!(write(&mut common, &mut native, base, &settings).is_err());
        settings.pause_refresh = 1;
        settings.groups = vec![0x0300_0000_0001; 2];
        assert!(write(&mut common, &mut native, base, &settings).is_err());
        settings.groups.clear();
        common.words.insert(RESET, 0);
        assert!(write(&mut common, &mut native, base, &settings).is_err());
        common.words.insert(RESET, 1);
        native.words.insert(0x34, 0x3f);
        assert!(write(&mut common, &mut native, base, &settings).is_err());
        assert!(common.writes.is_empty());
        assert!(native.writes.is_empty());
    }

    #[test]
    fn alignment_requires_fec_lock_only_when_fec_is_enabled() {
        let base = 0x3000;
        let (_, mut native) = registers(base);
        native.words.insert(base + 0xc04, 5);
        assert!(!aligned(&native, base).unwrap());
        native.words.insert(base + 0xc38, 1);
        assert!(aligned(&native, base).unwrap());
        native.words.insert(base + 0x40, 0xa01);
        native.words.insert(base + 0x44, 0x1801);
        native.words.insert(base + 0xc38, 0);
        assert!(aligned(&native, base).unwrap());
        native.words.insert(base + 0xc04, 0);
        assert!(!aligned(&native, base).unwrap());
        native.words.insert(base + 0x40, 0x0008_0a01);
        assert!(fec(&native, base).is_err());
    }

    #[test]
    fn readback_detects_inconsistent_pause_sources_and_timing() {
        let base = 0x1000;
        let (mut common, mut native) = registers(base);
        let settings = Settings::new(0x0200_0000_0001);
        write(&mut common, &mut native, base, &settings).unwrap();
        native.words.insert(base + 0x90, 99);
        assert!(read(&common, &native, base).is_err());
        write(&mut common, &mut native, base, &settings).unwrap();
        native.words.insert(base + 0x60, 99);
        assert!(read(&common, &native, base).is_err());
    }
}

// The caller holds the port flush and both TX and RX SerDes resets throughout these writes.
pub fn write(
    common: &mut impl Registers,
    native: &mut impl Registers,
    base: usize,
    settings: &Settings,
) -> Result<()> {
    settings.validate(group_count(common)?)?;
    check_native(native, base)?;
    if common.read(RESET)? & 1 == 0
        || [base, base + 0x1000].iter().any(|address| {
            native
                .read(address + 0xf0)
                .map_or(true, |value| value & 2 == 0)
                || native
                    .read(address + 0xf8)
                    .map_or(true, |value| value & 2 == 0)
        })
    {
        return Err(invalid(
            "Hold the port and both native SerDes channels in reset before configuration.",
        ));
    }
    common.write(
        0x28,
        u32::from(settings.pause_quanta) | (u32::from(settings.pause_refresh) << 16),
    )?;
    common.write(0x44, settings.max_frame)?;
    configure(
        common,
        native,
        base,
        settings.address,
        settings.pause_priority,
    )?;
    native.update(base + 4, 0x3fff_0000, settings.rx_max_frame << 16)?;
    for offset in [0x40, 0x44] {
        native.update(base + offset, 31 << 16, settings.fec.native() << 16)?;
    }
    common.write(CONTROL, settings.control())?;
    write_filter(common, settings)?;
    if read(common, native, base)? != *settings {
        return Err(invalid(
            "Runtime configuration readback did not match the requested settings.",
        ));
    }
    Ok(())
}

pub fn write_filter(common: &mut impl Registers, settings: &Settings) -> Result<()> {
    settings.validate(group_count(common)?)?;
    for index in 0..group_count(common)? {
        common.write(0x114 + index * 8, 0)?;
        if let Some(&group) = settings.groups.get(index) {
            common.address(0x110 + index * 8, group | (1 << 63))?;
        }
    }
    common.write(
        0x100,
        u32::from(settings.filter)
            | (u32::from(settings.broadcast) << 1)
            | (u32::from(settings.all_groups) << 2),
    )?;
    Ok(())
}

pub fn read(common: &impl Registers, native: &impl Registers, base: usize) -> Result<Settings> {
    let control = common.read(CONTROL)?;
    let filter = common.read(0x100)?;
    let timing = common.read(0x28)?;
    let address = u64::from(common.read(0x104)?) | (u64::from(common.read(0x108)? & 0xffff) << 32);
    let mut groups = Vec::new();
    for index in 0..group_count(common)? {
        let high = common.read(0x114 + index * 8)?;
        if high & (1 << 31) != 0 {
            groups.push(
                u64::from(common.read(0x110 + index * 8)?) | (u64::from(high & 0xffff) << 32),
            );
        }
    }
    for offset in [0x80, 0x90] {
        let source = u64::from(native.read(base + offset)?)
            | (u64::from(native.read(base + offset + 4)? & 0xffff) << 32);
        if source != address {
            return Err(invalid(
                "The receive filter and native pause source addresses differ, initialize the port.",
            ));
        }
    }
    let quanta = timing & 0xffff;
    if native.read(base + 0x60)? & 0xffff != timing >> 16
        || native.read(base + 0x74)? & 0xffff != quanta
    {
        return Err(invalid(
            "Common and native pause timing differ, initialize the port.",
        ));
    }
    for offset in [0x64, 0x68, 0x6c, 0x70] {
        if native.read(base + offset)? != quanta | (quanta << 16) {
            return Err(invalid(
                "Native PFC quanta differ from the common pause timing.",
            ));
        }
    }
    Ok(Settings {
        address,
        groups,
        filter: filter & 1 != 0,
        broadcast: filter & 2 != 0,
        all_groups: filter & 4 != 0,
        fec: fec(native, base)?,
        pause_priority: if control & 0x80 != 0 {
            Some(((control >> 4) & 7) as u8)
        } else {
            None
        },
        rx_pause: control & 4 != 0,
        tx_pause: control & 8 != 0,
        pause_quanta: quanta as u16,
        pause_refresh: (timing >> 16) as u16,
        max_frame: common.read(0x44)?,
        rx_max_frame: (native.read(base + 4)? >> 16) & 0x3fff,
    })
}
