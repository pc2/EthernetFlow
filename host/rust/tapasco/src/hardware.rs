use crate::{identify, invalid, Registers, Result, CONTROL, COUNTER_LAYOUT, RESET, STATUS};
use crate::{settings, terminal, Fec, Settings};
use std::collections::BTreeMap;
use std::sync::atomic::{fence, Ordering};
use std::time::{Duration, Instant};
use tapasco::device::Device;

const CAPABILITIES: usize = 0x04c;
const GT_RX_RESET: usize = 0x050;
const GT_RESET_DONE: usize = 0x054;

struct Mmio<'a>(&'a mut [u8]);

impl Mmio<'_> {
    fn pointer(&self, offset: usize) -> Result<*mut u32> {
        if offset % 4 != 0 || offset.checked_add(4).is_none_or(|end| end > self.0.len()) {
            return Err(invalid("The register offset is outside the component."));
        }
        let pointer = self.0.as_ptr().wrapping_add(offset) as *mut u32;
        if pointer.align_offset(4) != 0 {
            return Err(invalid("The component mapping is not word aligned."));
        }
        Ok(pointer)
    }
}

impl Registers for Mmio<'_> {
    fn read(&self, offset: usize) -> Result<u32> {
        let pointer = self.pointer(offset)?;
        fence(Ordering::SeqCst);
        // The checked word lies within the mapped component and its Device remains alive.
        let value = unsafe { pointer.read_volatile() };
        fence(Ordering::SeqCst);
        Ok(u32::from_le(value))
    }

    fn write(&mut self, offset: usize, value: u32) -> Result<()> {
        let pointer = self.pointer(offset)?;
        fence(Ordering::SeqCst);
        // Exclusive device access serializes register writes.
        unsafe { pointer.write_volatile(value.to_le()) };
        fence(Ordering::SeqCst);
        Ok(())
    }
}

fn with_port<T>(
    device: &Device,
    port: u8,
    operation: impl FnOnce(&mut Mmio<'_>, &mut Mmio<'_>, usize) -> Result<T>,
) -> Result<T> {
    // The two distinct components are mapped once and dropped before returning.
    let mut common = Mmio(unsafe {
        device.get_platform_component_memory(&format!("PLATFORM_COMPONENT_ETHERNETFLOW{port}"))?
    });
    let (core, base) = identify(&common)?;
    let mut native = Mmio(unsafe {
        device.get_platform_component_memory(&format!("PLATFORM_COMPONENT_DCMAC{core}"))?
    });
    operation(&mut common, &mut native, base)
}

fn stop(common: &mut impl Registers) -> Result<()> {
    common.update(CONTROL, 1, 0)?;
    let deadline = Instant::now() + Duration::from_secs(1);
    while common.read(STATUS)? & ((1 << 18) | (1 << 14)) != 1 << 18 {
        if Instant::now() >= deadline {
            return Err(invalid("Transmission did not drain within one second."));
        }
        std::thread::sleep(Duration::from_millis(1));
    }
    Ok(())
}

pub fn prepare_core(device: &Device, port: u8) -> Result<()> {
    let (core, threshold) = with_port(device, port, |common, native, _| {
        Ok((
            identify(common)?.0,
            native.read(settings::AXIS_TAF_BP_THRESH)?,
        ))
    })?;
    if threshold == 0 {
        return Ok(());
    }
    let mut ports = Vec::new();
    for name in device.get_available_platform_components() {
        if name.starts_with("PLATFORM_COMPONENT_ETHERNETFLOW") {
            // Each platform component has a distinct register aperture.
            let common = Mmio(unsafe { device.get_platform_component_memory(&name)? });
            if identify(&common)?.0 == core {
                ports.push(common);
            }
        }
    }
    // The native aperture is distinct from every common port aperture.
    let mut native = Mmio(unsafe {
        device.get_platform_component_memory(&format!("PLATFORM_COMPONENT_DCMAC{core}"))?
    });
    if let Some(previous) = settings::prepare_core(&mut native, &ports)? {
        eprint!(
            "{}",
            terminal::table(
                ["DCMAC", "AXIS TAF BP threshold before", "After"],
                [[
                    core.to_string(),
                    format!("{previous:#010x}"),
                    "0x00000000".into(),
                ]]
            )
        );
    }
    Ok(())
}

pub fn initialize(
    device: &Device,
    port: u8,
    mac: u64,
    priority: Option<u8>,
    pause: bool,
) -> Result<()> {
    let mut settings = Settings::new(mac);
    settings.pause_priority = priority;
    settings.rx_pause = pause;
    settings.tx_pause = pause;
    initialize_settings(device, port, &settings, false)
}

pub fn initialize_traced(device: &Device, port: u8, mac: u64, priority: Option<u8>) -> Result<()> {
    let mut settings = Settings::new(mac);
    settings.pause_priority = priority;
    initialize_settings(device, port, &settings, true)
}

pub fn initialize_settings(
    device: &Device,
    port: u8,
    settings: &Settings,
    trace: bool,
) -> Result<()> {
    with_port(device, port, |common, native, base| {
        settings.validate(settings::group_count(common)?)?;
        settings::check_native(native, base)?;
        let started = Instant::now();
        let observe = |stage: &str, common: &Mmio<'_>, native: &Mmio<'_>| -> Result<()> {
            if trace {
                std::thread::sleep(Duration::from_millis(1));
                print!(
                    "{}",
                    terminal::table(
                        ["Port", "Stage", "Elapsed us", "Control", "Reset", "Status"],
                        [[
                            port.to_string(),
                            stage.into(),
                            started.elapsed().as_micros().to_string(),
                            format!("{:#04x}", common.read(CONTROL)?),
                            common.read(RESET)?.to_string(),
                            format!("{:#010x}", common.read(STATUS)?),
                        ]]
                    )
                );
                let mut rows = Vec::new();
                for channel in [0, 2] {
                    let address = 0x1000 + channel * 0x1000;
                    rows.push([
                        channel.to_string(),
                        format!("{:#010x}", native.read(address + 0xc04)?),
                        format!("{:#010x}", native.read(address + 0xc38)?),
                        format!("{:#010x}", native.read(address + 0xc3c)?),
                        format!("{:#010x}", native.read(address + 0x144)?),
                        format!("{:#010x}", native.read(address + 0x810)?),
                        format!("{:#010x}", native.read(address + 0x104)?),
                        format!("{:#010x}", native.read(address + 0x0f0)?),
                        format!("{:#010x}", native.read(address + 0x0f8)?),
                    ]);
                }
                print!(
                    "{}",
                    terminal::table(
                        [
                            "Native port",
                            "RX PHY",
                            "RX FEC",
                            "Lane mapping",
                            "RX MAC",
                            "TX FEC",
                            "TX MAC",
                            "RX reset",
                            "TX reset"
                        ],
                        rows
                    )
                );
            }
            Ok(())
        };
        observe("before", common, native)?;
        settings::check_native(native, base)?;
        if common.read(RESET)? != 0 || native.read(0x0f0)? & 1 != 0 || native.read(0x0f8)? & 1 != 0
        {
            return Err(invalid(
                "Initialization requires released port and core resets.",
            ));
        }
        // Both native channels belong to this 200G port and must reset together.
        let channels = [base, base + 0x1000];
        for address in channels {
            if native.read(address + 0x030)? & 1 != 0
                || native.read(address + 0x038)? & 1 != 0
                || native.read(address + 0x0f0)? & 2 != 0
                || native.read(address + 0x0f8)? & 2 != 0
            {
                return Err(invalid(
                    "Initialization requires released native channel and SerDes resets.",
                ));
            }
        }
        stop(common)?;
        observe("transmission_disabled", common, native)?;
        common.write(CONTROL, 0)?;
        observe("pause_disabled", common, native)?;
        common.write(RESET, 1)?;
        for address in channels {
            native.update(address + 0x0f8, 2, 2)?;
            native.update(address + 0x0f0, 2, 2)?;
        }
        std::thread::sleep(Duration::from_millis(1));
        observe("reset_asserted", common, native)?;
        settings::write(common, native, base, settings)?;
        observe("configuration_written", common, native)?;
        // PG369 requires TX_INIT after SerDes release while channel flush remains asserted.
        for address in channels {
            native.update(address + 0x0f8, 2, 0)?;
        }
        std::thread::sleep(Duration::from_millis(1));
        observe("tx_serdes_released", common, native)?;
        let deadline = Instant::now() + Duration::from_secs(1);
        loop {
            let state = native.read(base + 0x104)?;
            if state & 1 != 0 {
                break;
            }
            if Instant::now() >= deadline {
                return Err(invalid(&format!(
                    "Physical port {port} did not enter TX_INIT while flushed, tx_mac={state:#010x}, tx_fec={:#010x}.",
                    native.read(base + 0x810)?
                )));
            }
            std::thread::sleep(Duration::from_millis(1));
        }
        observe("tx_initialized", common, native)?;
        common.write(RESET, 0)?;
        std::thread::sleep(Duration::from_millis(1));
        observe("reset_released", common, native)?;
        // RX SerDes release follows channel flush release by at least 50 core cycles.
        for address in channels {
            native.update(address + 0x0f0, 2, 0)?;
        }
        std::thread::sleep(Duration::from_millis(1));
        observe("rx_serdes_released", common, native)?;
        common.write(CONTROL, settings.control() | 1)?;
        observe("transmission_enabled", common, native)
    })
}

pub fn disable(device: &Device, port: u8) -> Result<()> {
    with_port(device, port, |common, _, _| stop(common))
}

pub fn prepare_traffic(
    device: &Device,
    port: u8,
    mac: u64,
    priority: Option<u8>,
    pause: bool,
) -> Result<()> {
    let mut settings = Settings::new(mac);
    settings.pause_priority = priority;
    settings.rx_pause = pause;
    settings.tx_pause = pause;
    prepare_settings(device, port, &settings)
}

pub fn prepare_settings(device: &Device, port: u8, settings: &Settings) -> Result<()> {
    with_port(device, port, |common, native, base| {
        settings.validate(settings::group_count(common)?)?;
        settings::check_native(native, base)?;
        let current = settings::read(common, native, base)?;
        if current.address != settings.address
            || current.fec != settings.fec
            || current.pause_quanta != settings.pause_quanta
            || current.pause_refresh != settings.pause_refresh
            || current.max_frame != settings.max_frame
            || current.rx_max_frame != settings.rx_max_frame
        {
            return Err(invalid("Link reuse requires matching addresses, FEC, timing and frame limits, initialize the ports first."));
        }
        require_gt(common)?;
        let own = u64::from(common.read(0x104)?) | (u64::from(common.read(0x108)?) << 32);
        if own != settings.address
            || common.read(RESET)? != 0
            || common.read(GT_RX_RESET)? != 0
            || common.read(GT_RESET_DONE)? != 0xff
            || native.read(0x0f0)? & 1 != 0
            || native.read(0x0f8)? & 1 != 0
            || !settings::aligned(native, base)?
        {
            return Err(invalid("Link reuse requires initialized, aligned ports with released resets and matching addresses."));
        }
        for address in [base, base + 0x1000] {
            if native.read(address + 0x030)? & 1 != 0
                || native.read(address + 0x038)? & 1 != 0
                || native.read(address + 0x0f0)? & 2 != 0
                || native.read(address + 0x0f8)? & 2 != 0
            {
                return Err(invalid(
                    "Link reuse requires released native channel and SerDes resets.",
                ));
            }
        }
        stop(common)?;
        settings::write_filter(common, settings)?;
        common.write(CONTROL, settings.control() | 1)
    })
}

pub fn read_settings(device: &Device, port: u8) -> Result<Settings> {
    with_port(device, port, |common, native, base| {
        settings::read(common, native, base)
    })
}

// Applications and peers must stop traffic before changing the configuration.
// Reconfiguration flushes this port and preserves the other port on its DCMAC.
pub fn update_settings(
    device: &Device,
    port: u8,
    update: impl FnOnce(&mut Settings) -> Result<()>,
) -> Result<()> {
    let mut settings = read_settings(device, port)?;
    update(&mut settings)?;
    initialize_settings(device, port, &settings, false)
}

pub fn set_address(device: &Device, port: u8, address: u64) -> Result<()> {
    update_settings(device, port, |settings| {
        settings.address = address;
        Ok(())
    })
}

pub fn set_fec(device: &Device, port: u8, fec: Fec) -> Result<()> {
    update_settings(device, port, |settings| {
        settings.fec = fec;
        Ok(())
    })
}

pub fn set_rx_pause(device: &Device, port: u8, enabled: bool) -> Result<()> {
    update_settings(device, port, |settings| {
        settings.rx_pause = enabled;
        Ok(())
    })
}

pub fn set_tx_pause(device: &Device, port: u8, enabled: bool) -> Result<()> {
    update_settings(device, port, |settings| {
        settings.tx_pause = enabled;
        Ok(())
    })
}

pub fn set_pause_priority(device: &Device, port: u8, priority: Option<u8>) -> Result<()> {
    update_settings(device, port, |settings| {
        settings.pause_priority = priority;
        Ok(())
    })
}

pub fn set_pause_timing(device: &Device, port: u8, quanta: u16, refresh: u16) -> Result<()> {
    update_settings(device, port, |settings| {
        settings.pause_quanta = quanta;
        settings.pause_refresh = refresh;
        Ok(())
    })
}

pub fn set_frame_limits(device: &Device, port: u8, tx: u32, rx: u32) -> Result<()> {
    update_settings(device, port, |settings| {
        settings.max_frame = tx;
        settings.rx_max_frame = rx;
        Ok(())
    })
}

pub fn set_filter(device: &Device, port: u8, enabled: bool) -> Result<()> {
    update_settings(device, port, |settings| {
        settings.filter = enabled;
        Ok(())
    })
}

pub fn set_broadcast(device: &Device, port: u8, enabled: bool) -> Result<()> {
    update_settings(device, port, |settings| {
        settings.broadcast = enabled;
        Ok(())
    })
}

pub fn set_all_groups(device: &Device, port: u8, enabled: bool) -> Result<()> {
    update_settings(device, port, |settings| {
        settings.all_groups = enabled;
        Ok(())
    })
}

pub fn join_group(device: &Device, port: u8, group: u64) -> Result<()> {
    update_settings(device, port, |settings| {
        if !settings.groups.contains(&group) {
            settings.groups.push(group);
        }
        Ok(())
    })
}

pub fn leave_group(device: &Device, port: u8, group: u64) -> Result<()> {
    update_settings(device, port, |settings| {
        settings.groups.retain(|value| *value != group);
        Ok(())
    })
}

pub fn configure_filter(
    device: &Device,
    port: u8,
    case: &str,
    index: usize,
    group: u64,
) -> Result<()> {
    with_port(device, port, |common, _, _| {
        let groups = ((common.read(0x18)? >> 17) & 127) as usize;
        let membership = matches!(case, "multicast_joined" | "multicast_removed");
        if membership && index >= groups {
            return Err(invalid(
                "The selected multicast entry is outside the hardware table.",
            ));
        }
        for entry in 0..groups {
            common.write(0x114 + entry * 8, 0)?;
        }
        if membership {
            common.write(0x110 + index * 8, group as u32)?;
            common.write(0x114 + index * 8, (group >> 32) as u32 | (1 << 31))?;
            if case == "multicast_removed" {
                common.update(0x114 + index * 8, 1 << 31, 0)?;
            }
        }
        let control = match case {
            "promiscuous" => 0,
            "broadcast_drop" => 1,
            "multicast_all" => 7,
            _ => 3,
        };
        common.write(0x100, control)
    })
}

pub fn exercise_rx_recovery(device: &Device, port: u8) -> Result<()> {
    eprint!(
        "{}",
        terminal::table(
            ["Recovery port", "Stage"],
            [[port.to_string(), "assert_gt_rx_reset".into()]]
        )
    );
    with_port(device, port, |common, _, _| {
        require_gt(common)?;
        if common.read(RESET)? != 0
            || common.read(GT_RX_RESET)? != 0
            || common.read(GT_RESET_DONE)? != 0xff
        {
            return Err(invalid(
                "The recovery test requires all GT lanes to be ready.",
            ));
        }
        common.write(GT_RX_RESET, 1)
    })?;
    let held = (|| -> Result<()> {
        with_port(device, port, |common, native, base| {
            wait_gt(common, 0, Duration::from_secs(1))?;
            std::thread::sleep(Duration::from_millis(50));
            if common.read(GT_RESET_DONE)? & 0xf0 != 0xf0 {
                return Err(invalid("GT transmit lanes were affected by receive reset."));
            }
            eprint!(
                "{}",
                terminal::table(
                    ["Recovery port", "Stage", "RX PHY"],
                    [[
                        port.to_string(),
                        "reset_observed".into(),
                        format!("{:#x}", native.read(base + 0xc04)?),
                    ]]
                )
            );
            Ok(())
        })?;
        for other in 0..4 {
            if other != port {
                with_port(device, other, |common, native, base| {
                    if common.read(GT_RESET_DONE)? != 0xff || !settings::aligned(native, base)? {
                        return Err(invalid(&format!(
                            "Receive reset on port {port} disturbed port {other}."
                        )));
                    }
                    Ok(())
                })?;
            }
        }
        Ok(())
    })();
    // Release the deliberate reset even when a fault observation fails.
    with_port(device, port, |common, _, _| common.write(GT_RX_RESET, 0))?;
    held?;
    with_port(device, port, |common, _, _| {
        wait_gt(common, 15, Duration::from_secs(2))
    })?;
    reset_rx_core(device, port)?;
    for other in 0..4 {
        with_port(device, other, |_, native, base| wait_rx(native, base))?;
    }
    eprint!(
        "{}",
        terminal::table(
            ["Recovery port", "Stage"],
            [[port.to_string(), "all_links_aligned".into()]]
        )
    );
    Ok(())
}

fn require_gt(common: &impl Registers) -> Result<()> {
    if common.read(CAPABILITIES)? & 1 == 0 {
        return Err(invalid(
            "This image does not expose GT receive reset control, load the GT recovery image.",
        ));
    }
    Ok(())
}

pub fn require_gt_control(device: &Device, port: u8) -> Result<()> {
    with_port(device, port, |common, _, _| require_gt(common))
}

fn wait_gt(common: &impl Registers, expected: u32, timeout: Duration) -> Result<()> {
    let deadline = Instant::now() + timeout;
    loop {
        let done = common.read(GT_RESET_DONE)?;
        if done & 15 == expected {
            return Ok(());
        }
        if Instant::now() >= deadline {
            return Err(invalid(&format!(
                "GT receive reset status {done:#04x} did not reach {expected:#04x}."
            )));
        }
        std::thread::sleep(Duration::from_millis(1));
    }
}

fn reset_gt_rx(common: &mut impl Registers) -> Result<()> {
    require_gt(common)?;
    if common.read(RESET)? != 0 || common.read(GT_RX_RESET)? != 0 {
        return Err(invalid(
            "Release the port and GT receive resets before link recovery.",
        ));
    }
    if common.read(GT_RESET_DONE)? & 0xf0 != 0xf0 {
        return Err(invalid(
            "All four GT transmit lanes must complete reset before receive recovery.",
        ));
    }
    common.write(GT_RX_RESET, 1)?;
    std::thread::sleep(Duration::from_millis(1));
    let asserted = wait_gt(common, 0, Duration::from_secs(1));
    common.write(GT_RX_RESET, 0)?;
    asserted?;
    wait_gt(common, 15, Duration::from_secs(2))?;
    if common.read(GT_RESET_DONE)? & 0xf0 != 0xf0 {
        return Err(invalid(
            "GT transmit reset completion was lost during receive recovery.",
        ));
    }
    Ok(())
}

fn wait_rx(native: &impl Registers, base: usize) -> Result<()> {
    let deadline = Instant::now() + Duration::from_secs(5);
    let mut aligned_since = None;
    loop {
        let ready = settings::aligned(native, base)?;
        let now = Instant::now();
        if ready {
            let started = aligned_since.get_or_insert(now);
            if now.duration_since(*started) >= Duration::from_millis(500) {
                return Ok(());
            }
        } else {
            aligned_since = None;
        }
        if now >= deadline {
            return Err(invalid(
                "Receive alignment did not recover within five seconds.",
            ));
        }
        std::thread::sleep(Duration::from_millis(10));
    }
}

pub fn recover_links(device: &Device, ports: &[u8]) -> Result<()> {
    let mut failed = Vec::new();
    let mut cores = BTreeMap::new();
    for &port in ports {
        let (core, aligned) = with_port(device, port, |common, native, base| {
            require_gt(common)?;
            Ok((identify(common)?.0, settings::aligned(native, base)?))
        })?;
        if !aligned {
            failed.push(port);
            cores.insert(core, port);
        }
    }
    // GT receive clocks must be running before the shared DCMAC receive core is released.
    for port in failed {
        eprintln!("Resetting the GT receive datapath on physical port {port}.");
        with_port(device, port, |common, _, _| reset_gt_rx(common))?;
    }
    for (core, port) in cores {
        eprintln!("Resetting the DCMAC {core} receive core after GT recovery.");
        reset_rx_core(device, port)?;
    }
    for &port in ports {
        with_port(device, port, |_, native, base| wait_rx(native, base))?;
    }
    Ok(())
}

pub fn recover_rx(device: &Device, port: u8) -> Result<()> {
    with_port(device, port, |common, native, base| {
        if common.read(RESET)? != 0 || native.read(0x0f0)? & 1 != 0 {
            return Err(invalid(
                "Release the port and receive core resets before receive recovery.",
            ));
        }
        // A 200G port occupies two adjacent native channels.
        let channels = [base, base + 0x1000];
        for address in channels {
            if native.read(address + 0x030)? & 1 != 0 || native.read(address + 0x0f0)? & 3 != 0 {
                return Err(invalid(
                    "Receive recovery requires released native channel and port resets.",
                ));
            }
        }
        if !settings::aligned(native, base)? {
            // PG369 requires channel flush to release before the receive SerDes reset.
            for address in channels {
                native.update(address + 0x030, 1, 1)?;
                native.update(address + 0x0f0, 2, 2)?;
            }
            std::thread::sleep(Duration::from_millis(1));
            for address in channels {
                native.update(address + 0x030, 1, 0)?;
            }
            std::thread::sleep(Duration::from_millis(1));
            for address in channels {
                native.update(address + 0x0f0, 2, 0)?;
            }
        }
        wait_rx(native, base)
    })
}

pub fn reset_rx_core(device: &Device, port: u8) -> Result<()> {
    let core = with_port(device, port, |common, _, _| Ok(identify(common)?.0))?;
    let mut active = 0u8;
    for name in device.get_available_platform_components() {
        if let Some(index) = name.strip_prefix("PLATFORM_COMPONENT_ETHERNETFLOW") {
            let physical: u8 = index.parse()?;
            with_port(device, physical, |common, _, base| {
                if identify(common)?.0 == core {
                    if common.read(RESET)? != 0 {
                        return Err(invalid(
                            "Release all EthernetFlow port resets on this DCMAC before receive core recovery.",
                        ));
                    }
                    active |= 3 << ((base - 0x1000) / 0x1000);
                }
                Ok(())
            })?;
        }
    }
    if active == 0 {
        return Err(invalid(
            "The DCMAC has no mapped EthernetFlow receive channels.",
        ));
    }
    with_port(device, port, |common, native, _| {
        if common.read(RESET)? != 0 || native.read(0x0f0)? != 0 {
            return Err(invalid(
                "Release the port and receive core resets before receive core recovery.",
            ));
        }
        let mut channels = Vec::new();
        for channel in 0..6 {
            let address = 0x1000 + channel * 0x1000;
            channels.push((
                address,
                native.read(address + 0x030)?,
                native.read(address + 0x0f0)?,
            ));
        }
        // A receive core reset requires all six channels to be flushed and held in reset.
        native.update(0x0f0, 1, 1)?;
        for &(address, flush, serdes) in &channels {
            native.write(address + 0x030, flush | 1)?;
            native.write(address + 0x0f0, serdes | 2)?;
        }
        std::thread::sleep(Duration::from_millis(1));
        native.update(0x0f0, 1, 0)?;
        std::thread::sleep(Duration::from_millis(1));
        // Unused channels remain flushed and held in SerDes reset.
        for (channel, &(address, flush, _)) in channels.iter().enumerate() {
            if active & (1 << channel) != 0 {
                native.write(address + 0x030, flush)?;
            }
        }
        std::thread::sleep(Duration::from_millis(1));
        for (channel, &(address, _, serdes)) in channels.iter().enumerate() {
            if active & (1 << channel) != 0 {
                native.write(address + 0x0f0, serdes)?;
            }
        }
        Ok(())
    })
}

pub fn clear_counters(device: &Device, port: u8) -> Result<()> {
    with_port(device, port, |common, _, _| {
        common.write(0x14, 1)?;
        std::thread::sleep(Duration::from_millis(1));
        common.write(0x14, 0)
    })
}

#[derive(Debug, Default)]
pub struct FecSample {
    pub codewords: u64,
    pub corrected: u64,
    pub uncorrectable: u64,
    pub phy_history: u32,
    pub fec_history: u32,
}

pub fn sample_fec(device: &Device, port: u8) -> Result<FecSample> {
    with_port(device, port, |_, native, base| {
        if settings::fec(native, base)? == Fec::None {
            return Ok(FecSample {
                phy_history: native.read(base + 0xc00)?,
                ..FecSample::default()
            });
        }
        // A software port tick snapshots and clears the interval counters in coupled mode.
        native.update(base + 0x044, 1 << 11, 1 << 11)?;
        native.write(base + 0x0f4, 0)?;
        native.write(base + 0x0f4, 1)?;
        std::thread::sleep(Duration::from_millis(1));
        let deadline = Instant::now() + Duration::from_secs(1);
        while native.read(base + 0xc08)? & 1 == 0 {
            if Instant::now() >= deadline {
                return Err(invalid(&format!(
                    "FEC statistics did not become ready on physical port {port}."
                )));
            }
            std::thread::sleep(Duration::from_millis(1));
        }
        let count = |offset| -> Result<u64> {
            let low = native.read(base + offset)?;
            let high = native.read(base + offset + 4)? & 0x001f_ffff;
            Ok((u64::from(high) << 32) | u64::from(low))
        };
        Ok(FecSample {
            codewords: count(0xe48)?,
            corrected: count(0xe50)?,
            uncorrectable: count(0xe58)?,
            phy_history: native.read(base + 0xc00)?,
            fec_history: native.read(base + 0xc34)?,
        })
    })
}

pub fn begin_fec_monitoring(device: &Device, port: u8) -> Result<()> {
    sample_fec(device, port)?;
    with_port(device, port, |_, native, base| {
        // Latched status is cleared after initialization so later link loss remains visible.
        native.write(base + 0xc00, u32::MAX)?;
        native.write(base + 0xc34, u32::MAX)
    })
}

#[derive(Debug)]
pub struct Status {
    pub core: u32,
    pub native_port: usize,
    pub control: u32,
    pub status: u32,
    pub fifo: u32,
    pub rx_phy: u32,
    pub rx_fec: u32,
    pub fec: Fec,
    pub aligned: bool,
    pub tx_mac: u32,
    pub max_frame: u32,
    pub counters: Vec<u64>,
}

pub fn status(device: &Device, port: u8) -> Result<Status> {
    with_port(device, port, |common, native, base| {
        let (core, _) = identify(common)?;
        Ok(Status {
            core,
            native_port: base / 0x1000 - 1,
            control: common.read(CONTROL)?,
            status: common.read(STATUS)?,
            fifo: common.read(0x2c)?,
            rx_phy: native.read(base + 0xc04)?,
            rx_fec: native.read(base + 0xc38)?,
            fec: settings::fec(native, base)?,
            aligned: settings::aligned(native, base)?,
            tx_mac: native.read(base + 0x104)?,
            max_frame: common.read(0x44)?,
            counters: COUNTER_LAYOUT
                .iter()
                .map(|&(_, word, wide)| common.counter(word, wide))
                .collect::<Result<_>>()?,
        })
    })
}

pub fn diagnostic_registers(device: &Device, port: u8) -> Result<Vec<(&'static str, u32)>> {
    with_port(device, port, |common, native, base| {
        let mut values = vec![
            ("ethernetflow_reset", common.read(RESET)?),
            ("capabilities", common.read(CAPABILITIES)?),
            ("gt_rx_reset", common.read(GT_RX_RESET)?),
            ("gt_reset_done", common.read(GT_RESET_DONE)?),
        ];
        for (name, offset) in [
            ("dcmac_revision", 0x000),
            ("global_mode", 0x004),
            ("clock_disable", 0x010),
            ("block_disable", 0x014),
            ("axis_taf_bp_thresh", settings::AXIS_TAF_BP_THRESH),
            ("rx_core_control", 0x0f0),
            ("tx_core_control", 0x0f8),
        ] {
            values.push((name, native.read(offset)?));
        }
        for (name, offset) in [
            ("tx_configuration", 0x000),
            ("rx_configuration", 0x004),
            ("tx_mode", 0x040),
            ("rx_mode", 0x044),
            ("tx_global_pause_da_low", 0x078),
            ("tx_global_pause_da_high", 0x07c),
            ("tx_global_pause_sa_low", 0x080),
            ("tx_global_pause_sa_high", 0x084),
            ("tx_priority_pause_da_low", 0x088),
            ("tx_priority_pause_da_high", 0x08c),
            ("tx_priority_pause_sa_low", 0x090),
            ("tx_priority_pause_sa_high", 0x094),
            ("tx_global_pause_type_opcode", 0x098),
            ("tx_priority_pause_type_opcode", 0x09c),
            ("rx_flow_control", 0x0ac),
            ("rx_priority_pause_type_opcode", 0x0b0),
            ("rx_global_pause_type_opcode", 0x0b4),
            ("rx_control_types", 0x0b8),
            ("rx_priority_control_opcodes", 0x0bc),
            ("rx_global_control_opcodes", 0x0c0),
            ("rx_pause_multicast_low", 0x0cc),
            ("rx_pause_multicast_high", 0x0d0),
            ("rx_channel_flush", 0x030),
            ("tx_channel_flush", 0x038),
            ("rx_port_control", 0x0f0),
            ("tx_port_control", 0x0f8),
            ("paired_rx_channel_flush", 0x1030),
            ("paired_tx_channel_flush", 0x1038),
            ("paired_rx_port_control", 0x10f0),
            ("paired_tx_port_control", 0x10f8),
            ("tx_channel_status", 0x104),
            ("rx_channel_status", 0x144),
            ("tx_port_status", 0x184),
            ("rx_port_status", 0x1c4),
            ("tx_phy_status", 0x804),
            ("tx_fec_status", 0x810),
            ("rx_phy_status", 0xc04),
            ("rx_fec_status", 0xc38),
            ("rx_fec_mapping", 0xc3c),
            ("rx_fec_lane_fill_0", 0xc40),
            ("rx_fec_lane_fill_1", 0xc44),
        ] {
            values.push((name, native.read(base + offset)?));
        }
        Ok(values)
    })
}
