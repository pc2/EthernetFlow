// Copyright (c) 2026 Gerrit Pape.
// SPDX-License-Identifier: MIT

use ethernetflow_ctl::{
    hardware, invalid, parse_address, parse_mac, Result, Settings, COUNTER_LAYOUT,
};
use std::collections::HashMap;
use tapasco::tlkm::{tlkm_access, TLKM};

fn usage() {
    println!("ethernetflow-ctl DEVICE PORT prepare-core");
    println!("ethernetflow-ctl list\nethernetflow-ctl DEVICE PORT status\nethernetflow-ctl DEVICE PORT diagnose\nethernetflow-ctl DEVICE PORT init MAC [global|0..7]\nethernetflow-ctl DEVICE PORT trace-init MAC [global|0..7]\nethernetflow-ctl DEVICE PORT recover-link\nethernetflow-ctl DEVICE PORT recover-rx\nethernetflow-ctl DEVICE PORT reset-rx-core\nethernetflow-ctl DEVICE PORT disable\nethernetflow-ctl DEVICE PORT clear-counters");
    println!("ethernetflow-ctl DEVICE PORT settings\nethernetflow-ctl DEVICE PORT configure MAC [OPTIONS]\nethernetflow-ctl DEVICE PORT set SETTING VALUE\nethernetflow-ctl DEVICE PORT join-group MAC\nethernetflow-ctl DEVICE PORT leave-group MAC\nOptions and settings:\n  --address MAC --fec rs544|none --pause off|global|0..7\n  --rx-pause on|off --tx-pause on|off\n  --pause-quanta 65535 --pause-refresh 32767\n  --max-frame 9216 --rx-max-frame 9600\n  --filter on|off --broadcast on|off --all-groups on|off\n  --groups MAC,...|none\nUse setting names without -- for set.\nStop application and peer traffic before configuration changes.\nSet FEC on both cable ends, then check alignment.");
}

fn run() -> Result<()> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    if args.is_empty() || args == ["--help"] || args == ["-h"] {
        usage();
        return Ok(());
    }
    if args == ["list"] {
        let tlkm = TLKM::new()?;
        for device in tlkm.device_enum(&HashMap::new())? {
            println!("device={} name={}", device.id(), device.name());
            for name in device.get_available_platform_components() {
                if name.starts_with("PLATFORM_COMPONENT_ETHERNETFLOW")
                    || name.starts_with("PLATFORM_COMPONENT_DCMAC")
                {
                    println!("  {name}");
                }
            }
        }
        return Ok(());
    }
    if args.len() < 3 {
        return Err(invalid("Specify a device, physical port and command."));
    }
    let device_id: u32 = args[0].parse()?;
    let port: u8 = args[1].parse()?;
    if port > 3 {
        return Err(invalid("The physical port must be between zero and three."));
    }
    let command = args[2].as_str();
    let mut mac = 0;
    let mut priority = Some(3);
    let mut requested = None;
    match command {
        "configure" if args.len() >= 4 && (args.len() - 4) % 2 == 0 => {
            let mut settings = Settings::new(parse_mac(&args[3])?);
            for option in args[4..].chunks(2) {
                if !settings.option(&option[0], &option[1])? {
                    return Err(invalid("Unknown runtime setting, use --help."));
                }
            }
            settings.validate(32)?;
            requested = Some(settings);
        }
        "set" if args.len() == 5 => {}
        "join-group" | "leave-group" if args.len() == 4 => {
            parse_address(&args[3])?;
        }
        "init" | "trace-init" if matches!(args.len(), 4 | 5) => {
            mac = parse_mac(&args[3])?;
            if let Some(value) = args.get(4) {
                priority = if value == "global" {
                    None
                } else {
                    Some(value.parse()?)
                };
                if priority.is_some_and(|value| value > 7) {
                    return Err(invalid(
                        "The pause priority must be between zero and seven.",
                    ));
                }
            }
        }
        "settings" | "status" | "diagnose" | "prepare-core" | "recover-link" | "recover-rx"
        | "reset-rx-core" | "disable" | "clear-counters"
            if args.len() == 3 => {}
        _ => {
            return Err(invalid(
                "Invalid command or arguments, use --help for usage.",
            ))
        }
    }
    let tlkm = TLKM::new()?;
    let mut device = tlkm.device_alloc(device_id, &HashMap::new())?;
    if !matches!(command, "status" | "diagnose" | "settings") {
        device.change_access(tlkm_access::TlkmAccessExclusive)?;
    }
    match command {
        "prepare-core" => hardware::prepare_core(&device, port)?,
        "settings" => println!("{:#?}", hardware::read_settings(&device, port)?),
        "configure" => {
            hardware::initialize_settings(&device, port, requested.as_ref().unwrap(), false)?
        }
        "set" => hardware::update_settings(&device, port, |settings| {
            if !settings.option(&format!("--{}", args[3]), &args[4])? {
                return Err(invalid("Unknown runtime setting, use --help."));
            }
            Ok(())
        })?,
        "join-group" => hardware::join_group(&device, port, parse_address(&args[3])?)?,
        "leave-group" => hardware::leave_group(&device, port, parse_address(&args[3])?)?,
        "status" | "diagnose" => {
            let state = hardware::status(&device, port)?;
            let phy = state.rx_phy;
            println!(
                "physical_port={port} dcmac={} native_port={}",
                state.core, state.native_port
            );
            println!(
                "control={:#04x} status={:#010x} fifo={:#04x}",
                state.control, state.status, state.fifo
            );
            println!(
                "rx_ready={} rx_phy={phy:#010x} tx_mac={:#010x}",
                state.aligned, state.tx_mac
            );
            println!(
                "fec={} rx_fec={:#010x} max_frame={}",
                state.fec, state.rx_fec, state.max_frame
            );
            for ((name, _, _), value) in COUNTER_LAYOUT.iter().zip(state.counters) {
                println!("{name}={value}");
            }
            if command == "diagnose" {
                println!(
                    "image_timestamp={} image_versions={:?}",
                    device.status().timestamp,
                    device.status().versions
                );
                for (name, value) in hardware::diagnostic_registers(&device, port)? {
                    println!("{name}={value:#010x}");
                }
            }
        }
        "init" | "trace-init" => {
            if command == "trace-init" {
                hardware::initialize_traced(&device, port, mac, priority)?;
            } else {
                hardware::initialize(&device, port, mac, priority, true)?;
            }
            println!(
                "Configured physical port {port}, source {}, pause {}.",
                args[3],
                priority.map_or_else(|| "global".into(), |value| value.to_string())
            );
            println!("Check status for receive alignment before starting application traffic.");
        }
        "recover-link" => {
            hardware::recover_links(&device, &[port])?;
            println!("Receive alignment is stable on physical port {port}.");
        }
        "recover-rx" => {
            hardware::recover_rx(&device, port)?;
            println!("Receive alignment is stable on physical port {port}.");
        }
        "reset-rx-core" => {
            let core = hardware::status(&device, port)?.core;
            println!("Resetting reception on every port of DCMAC {core}.");
            hardware::reset_rx_core(&device, port)?;
            println!("Receive core reset is released, check alignment on every affected port.");
        }
        "disable" => {
            hardware::disable(&device, port)?;
            println!("Transmission is disabled on physical port {port}.");
        }
        "clear-counters" => {
            hardware::clear_counters(&device, port)?;
            println!("EthernetFlow counters are cleared on physical port {port}.");
        }
        _ => unreachable!(),
    }
    Ok(())
}

fn main() {
    if let Err(error) = run() {
        eprintln!("{error}");
        std::process::exit(1);
    }
}
