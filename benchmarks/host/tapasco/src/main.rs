use ethernetflow_bench::{
    failures, kernel_id, pair, peer, Config, Shape, ETHERTYPE, GROUP_MAC, SEED, STATUS_WORDS,
};
use ethernetflow_ctl::{hardware, invalid, output, terminal, Fec, Result, COUNTER_LAYOUT};
use std::collections::HashMap;
use std::fs::File;
use std::io::{BufWriter, Write};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tapasco::device::{Device, OffchipMemory, PEParameter};
use tapasco::pe::PE;
use tapasco::tlkm::{tlkm_access, TLKM};

static RELOAD_REQUIRED: AtomicBool = AtomicBool::new(false);

struct Buffer {
    memory: Arc<OffchipMemory>,
    address: u64,
    data: Box<[u8]>,
}

impl Buffer {
    fn new(device: &Device, bytes: usize) -> Result<Self> {
        let memory = device.default_memory()?;
        let data = vec![0; bytes].into_boxed_slice();
        let address = memory
            .allocator()
            .lock()
            .map_err(|_| invalid("The device allocator is poisoned."))?
            .allocate(bytes as u64, Some(data.as_ptr() as u64))?;
        Ok(Self {
            memory,
            address,
            data,
        })
    }

    fn clear(&mut self) -> Result<()> {
        self.data.fill(0);
        self.memory.dma().copy_to(&self.data, self.address)?;
        Ok(())
    }

    fn status(&mut self) -> Result<[u32; STATUS_WORDS]> {
        self.memory.dma().copy_from(self.address, &mut self.data)?;
        let mut words = [0; STATUS_WORDS];
        for (word, bytes) in words.iter_mut().zip(self.data.chunks_exact(4)) {
            *word = u32::from_le_bytes(bytes.try_into()?);
        }
        Ok(words)
    }
}

impl Drop for Buffer {
    fn drop(&mut self) {
        if let Ok(mut allocator) = self.memory.allocator().lock() {
            if let Err(error) = allocator.free(self.address) {
                eprintln!("Could not free device buffer: {error}");
            }
        }
    }
}

struct Kernel {
    port: u8,
    receiver: bool,
    pe: PE,
    buffers: Vec<Buffer>,
    words: [u32; STATUS_WORDS],
}

impl Kernel {
    fn new(device: &Device, port: u8, receiver: bool) -> Result<Self> {
        let pe = device.acquire_pe_without_job(kernel_id(port, receiver))?;
        if *pe.svm_in_use() {
            return Err(invalid(
                "The benchmark requires the ordinary AXI memory interface.",
            ));
        }
        pe.enable_interrupt()?;
        let mut buffers = Vec::new();
        if receiver {
            buffers.push(Buffer::new(device, 16 * 128)?);
        }
        buffers.push(Buffer::new(device, STATUS_WORDS * 4)?);
        Ok(Self {
            port,
            receiver,
            pe,
            buffers,
            words: [0; STATUS_WORDS],
        })
    }

    fn prepare(&mut self, config: &Config, shape: Shape, idle_cycles: u32) -> Result<()> {
        self.words.fill(0);
        self.buffers.last_mut().unwrap().clear()?;
        let local = config.source_address(self.port);
        let destination = config.destination(self.port);
        let receive_address = config.destination(peer(self.port));
        let scalars = if self.receiver {
            vec![
                (receive_address >> 32) as u32,
                receive_address as u32,
                (GROUP_MAC >> 32) as u32,
                GROUP_MAC as u32,
                ETHERTYPE,
                shape.size,
                shape.frames,
                16,
                idle_cycles,
                SEED,
                config.rx_interval,
                config.ack_mode(),
                shape.message_frames,
                shape.last_bytes,
                // The direct cable tests leave the second multicast address disabled.
                0,
                0,
            ]
        } else {
            vec![
                (destination >> 32) as u32,
                destination as u32,
                (local >> 32) as u32,
                local as u32,
                ETHERTYPE,
                shape.size,
                shape.frames,
                u32::from(self.port),
                SEED,
                config.gap_frames,
                config.gap_cycles,
                config.ack_mode(),
                idle_cycles,
                shape.message_frames,
                shape.last_bytes,
            ]
        };
        for (index, buffer) in self.buffers.iter().enumerate() {
            self.pe
                .set_arg(index, PEParameter::Single64(buffer.address))?;
        }
        for (index, value) in scalars.into_iter().enumerate() {
            self.pe
                .set_arg(self.buffers.len() + index, PEParameter::Single32(value))?;
        }
        Ok(())
    }

    fn start(&mut self) -> Result<()> {
        self.pe.start()?;
        Ok(())
    }

    fn poll(&mut self) -> Result<bool> {
        if !*self.pe.active() {
            return Ok(true);
        }
        if !self.pe.check_for_completion()? {
            return Ok(false);
        }
        self.words = self.buffers.last_mut().unwrap().status()?;
        Ok(true)
    }
}

impl Drop for Kernel {
    fn drop(&mut self) {
        if *self.pe.active() {
            RELOAD_REQUIRED.store(true, Ordering::Relaxed);
            eprintln!(
                "Port {} still has an active kernel, reload the image before retrying.",
                self.port
            );
            // Active kernels can still write these addresses after the host exits.
            for buffer in self.buffers.drain(..) {
                std::mem::forget(buffer);
            }
        }
    }
}

fn wait_links(device: &Device, config: &Config) -> Result<()> {
    let deadline = Instant::now() + Duration::from_millis(config.link_timeout_ms);
    let mut aligned_since = None;
    loop {
        let mut all_ready = true;
        for &port in &config.ports {
            let state = hardware::status(device, port)?;
            all_ready &=
                state.aligned && state.fec == config.settings.fec && state.status & (1 << 14) != 0;
        }
        let now = Instant::now();
        if all_ready {
            let start = aligned_since.get_or_insert(now);
            if now.duration_since(*start) >= Duration::from_millis(500) {
                return Ok(());
            }
        } else {
            aligned_since = None;
        }
        if now >= deadline {
            for &port in &config.ports {
                eprint!("{}", output::status(port, &hardware::status(device, port)?));
            }
            return Err(invalid(
                "The paired ports did not remain aligned for 500 ms.",
            ));
        }
        std::thread::sleep(Duration::from_millis(10));
    }
}

fn initialize(device: &Device, config: &Config) -> Result<()> {
    for &port in &config.ports {
        hardware::require_gt_control(device, port)?;
    }
    if !config.reuse_links {
        for &port in &config.ports {
            hardware::prepare_core(device, port)?;
        }
    }
    for &port in &config.ports {
        let settings = config.port_settings(port);
        if config.reuse_links {
            hardware::prepare_settings(device, port, &settings)?;
        } else {
            hardware::initialize_settings(device, port, &settings, false)?;
        }
        if config.filter_case != "unicast" {
            hardware::configure_filter(
                device,
                port,
                &config.filter_case,
                config.group_index,
                GROUP_MAC,
            )?;
        }
    }
    if !config.reuse_links {
        hardware::recover_links(device, &config.ports)?;
    }
    wait_links(device, config)?;
    for &port in &config.ports {
        hardware::clear_counters(device, port)?;
    }
    std::thread::sleep(Duration::from_millis(2));
    Ok(())
}

fn counter(state: &hardware::Status, name: &str) -> u64 {
    state.counters[COUNTER_LAYOUT
        .iter()
        .position(|entry| entry.0 == name)
        .unwrap()]
}

fn write_header(csv: &mut impl Write) -> Result<()> {
    write!(csv, "mode,iteration,port,peer,size,packets,message_bytes,message_frames,expected_frames,pause,rx_interval,clock_hz,tx_frames,rx_frames,rx_bytes,rx_frame_gbps,rx_lost,rx_reordered,rx_header_errors,rx_payload_errors,rx_length_errors,rx_foreign,rx_marked,rx_timeout,tx_stall_cycles,acks,ack_timeout,latency_min_ns,latency_mean_ns,latency_max_ns,rx_phy,tx_mac")?;
    for &(name, _, _) in COUNTER_LAYOUT {
        write!(csv, ",{name}")?;
    }
    writeln!(csv, ",rx_payload_gbps,rx_messages_per_second,tx_payload_gbps,fec_codewords,fec_corrected_codewords,fec_uncorrectable_codewords,rx_phy_history,rx_fec_history,filter_case,group_index,recovery_port,fec,fec_statistics_active,rx_pause,tx_pause,pause_quanta,pause_refresh,max_frame,rx_max_frame,source_mac,stale_frames,stale_bytes,passed")?;
    Ok(())
}

fn sample_fec(device: &Device, ports: &[u8], totals: &mut [hardware::FecSample]) -> Result<()> {
    for (&port, total) in ports.iter().zip(totals) {
        let sample = hardware::sample_fec(device, port)?;
        total.codewords += sample.codewords;
        total.corrected += sample.corrected;
        total.uncorrectable += sample.uncorrectable;
        total.phy_history = sample.phy_history;
        total.fec_history = sample.fec_history;
    }
    Ok(())
}

#[derive(Default)]
struct DrainSample {
    frames: u64,
    bytes: u64,
}

fn drain_receivers(
    device: &Device,
    config: &Config,
    kernels: &mut [Kernel],
    hz: f64,
) -> Result<Vec<DrainSample>> {
    let drain_config = config.drain_config();
    let cycles = (hz * f64::from(config.drain_idle_ms) / 1000.0).ceil();
    if !(1.0..=f64::from(u32::MAX)).contains(&cycles) {
        return Err(invalid(
            "The drain idle timeout exceeds the kernel cycle counter.",
        ));
    }
    let shape = Shape::new(64, 0, 0)?;
    for kernel in kernels.iter_mut().filter(|kernel| kernel.receiver) {
        kernel.prepare(&drain_config, shape, cycles as u32)?;
        kernel.start()?;
    }
    let started = Instant::now();
    loop {
        let mut done = true;
        for kernel in kernels.iter_mut().filter(|kernel| kernel.receiver) {
            done &= kernel.poll()?;
        }
        if done {
            break;
        }
        if started.elapsed() >= Duration::from_millis(config.timeout_ms) {
            return Err(invalid(
                "The receive streams did not become idle before the host timeout.",
            ));
        }
        std::thread::sleep(Duration::from_millis(1));
    }
    let mut samples = Vec::new();
    for &port in &config.ports {
        let kernel = kernels
            .iter()
            .find(|kernel| kernel.receiver && kernel.port == port)
            .unwrap();
        let sample = DrainSample {
            frames: u64::from(kernel.words[0]) + u64::from(kernel.words[5]),
            bytes: pair(&kernel.words, 3),
        };
        samples.push(sample);
        hardware::clear_counters(device, port)?;
    }
    eprintln!("Drain results.");
    eprint!(
        "{}",
        terminal::table(
            ["Port", "Stale frames", "Stale bytes"],
            config.ports.iter().zip(&samples).map(|(port, sample)| [
                port.to_string(),
                sample.frames.to_string(),
                sample.bytes.to_string(),
            ])
        )
    );
    Ok(samples)
}

fn fec_errors(
    state: &hardware::Status,
    sample: &hardware::FecSample,
    expected: Fec,
) -> Vec<String> {
    let mut errors = Vec::new();
    if !state.aligned
        || state.fec != expected
        || sample.phy_history & 5 != 5
        || state.fec == Fec::Rs544 && sample.fec_history & 3 != 1
    {
        errors.push("receive alignment".into());
    }
    if sample.uncorrectable != 0 {
        errors.push("uncorrectable FEC codewords".into());
    }
    if state.fec == Fec::Rs544
        && (sample.codewords == 0
            || sample.corrected > sample.codewords
            || sample.uncorrectable > sample.codewords)
    {
        errors.push("invalid FEC counter interval".into());
    }
    errors
}

fn check_fec(device: &Device, config: &Config, phase: &str) -> Result<()> {
    let mut failed = false;
    let mut rows = Vec::new();
    for &port in &config.ports {
        let sample = hardware::sample_fec(device, port)?;
        let state = hardware::status(device, port)?;
        let errors = fec_errors(&state, &sample, config.settings.fec);
        rows.push([
            port.to_string(),
            sample.codewords.to_string(),
            sample.corrected.to_string(),
            sample.uncorrectable.to_string(),
            format!("{:#x}", sample.phy_history),
            format!("{:#x}", sample.fec_history),
            errors.is_empty().to_string(),
            errors.join(", "),
        ]);
        failed |= !errors.is_empty();
    }
    eprintln!("FEC check, {phase}.");
    eprint!(
        "{}",
        terminal::table(
            [
                "Port",
                "Codewords",
                "Corrected",
                "Uncorrectable",
                "RX PHY history",
                "RX FEC history",
                "Passed",
                "Errors"
            ],
            rows
        )
    );
    if failed {
        return Err(invalid(
            "Link health failed before traffic, inspect the FEC samples and diagnostics.",
        ));
    }
    Ok(())
}

fn failure_diagnostics(device: &Device, ports: &[u8]) {
    for &port in ports {
        eprintln!("Failure diagnostics for port {port}.");
        match hardware::status(device, port) {
            Ok(status) => eprint!("{}", output::status(port, &status)),
            Err(error) => eprintln!("Status read failed: {error}"),
        }
        match hardware::diagnostic_registers(device, port) {
            Ok(registers) => {
                eprint!(
                    "{}",
                    terminal::table(
                        ["Register", "Value"],
                        registers
                            .into_iter()
                            .map(|(name, value)| [name.to_string(), format!("{value:#010x}")])
                    )
                );
            }
            Err(error) => eprintln!("Diagnostic register read failed: {error}"),
        }
    }
}

fn measure(
    device: &Device,
    config: &Config,
    kernels: &mut [Kernel],
    shape: Shape,
    iteration: u32,
    hz: f64,
    csv: &mut impl Write,
    initialize_link: bool,
) -> Result<bool> {
    let cycles = (hz * f64::from(config.idle_ms) / 1000.0).ceil();
    if !(1.0..=f64::from(u32::MAX)).contains(&cycles) {
        return Err(invalid(
            "The idle timeout exceeds the kernel cycle counter.",
        ));
    }
    config.validate_shape(shape)?;
    eprintln!("Measurement preparation.");
    eprint!(
        "{}",
        terminal::table(
            ["Iteration", "Frame bytes", "Packets", "Message bytes"],
            [[
                iteration.to_string(),
                shape.size.to_string(),
                shape.packets.to_string(),
                shape.message_bytes.to_string(),
            ]]
        )
    );
    if initialize_link || config.recover_port.is_some() {
        initialize(device, config)?;
        if let Some(port) = config.recover_port {
            hardware::exercise_rx_recovery(device, port)?;
        }
        if !config.reuse_links || config.recover_port.is_some() {
            for &port in &config.ports {
                hardware::begin_fec_monitoring(device, port)?;
            }
        }
    }
    check_fec(device, config, "preflight_start")?;
    let stale = drain_receivers(device, config, kernels, hz)?;
    check_fec(device, config, "preflight_ready")?;
    let mut fec: Vec<_> = config
        .ports
        .iter()
        .map(|_| hardware::FecSample::default())
        .collect();
    for kernel in kernels.iter_mut() {
        kernel.prepare(config, shape, cycles as u32)?;
    }
    if config.rx_delay_ms == 0 {
        for kernel in kernels
            .iter_mut()
            .filter(|kernel| kernel.receiver && config.receives(kernel.port))
        {
            kernel.start()?;
        }
    }
    for kernel in kernels
        .iter_mut()
        .filter(|kernel| !kernel.receiver && config.sends(kernel.port))
    {
        kernel.start()?;
    }
    let start = Instant::now();
    let mut sampled = start;
    let mut reported = start;
    let mut receivers_started = config.rx_delay_ms == 0;
    loop {
        if !receivers_started && start.elapsed() >= Duration::from_millis(config.rx_delay_ms) {
            for kernel in kernels
                .iter_mut()
                .filter(|kernel| kernel.receiver && config.receives(kernel.port))
            {
                kernel.start()?;
            }
            receivers_started = true;
        }
        let mut done = receivers_started;
        for kernel in kernels.iter_mut() {
            done &= kernel.poll()?;
        }
        if done {
            break;
        }
        if sampled.elapsed() >= Duration::from_secs(1) {
            sample_fec(device, &config.ports, &mut fec)?;
            sampled = Instant::now();
        }
        if reported.elapsed() >= Duration::from_secs(30) {
            let mut rows = Vec::new();
            for (&port, fec) in config.ports.iter().zip(&fec) {
                let state = hardware::status(device, port)?;
                rows.push([
                    port.to_string(),
                    counter(&state, "application_tx_frames").to_string(),
                    counter(&state, "application_rx_frames").to_string(),
                    fec.corrected.to_string(),
                    fec.uncorrectable.to_string(),
                ]);
            }
            eprintln!(
                "Progress after {:.1} seconds.",
                start.elapsed().as_secs_f64()
            );
            eprint!(
                "{}",
                terminal::table(
                    [
                        "Port",
                        "TX frames",
                        "RX frames",
                        "FEC corrected",
                        "FEC uncorrectable"
                    ],
                    rows
                )
            );
            reported = Instant::now();
        }
        if start.elapsed() >= Duration::from_millis(config.timeout_ms) {
            return Err(invalid("The benchmark exceeded its host timeout."));
        }
        std::thread::sleep(Duration::from_millis(1));
    }
    std::thread::sleep(Duration::from_millis(2));
    sample_fec(device, &config.ports, &mut fec)?;
    let mut passed = true;
    let mut delivery = Vec::new();
    let mut performance = Vec::new();
    for ((&port, fec), stale) in config.ports.iter().zip(&fec).zip(&stale) {
        let tx = &kernels
            .iter()
            .find(|kernel| kernel.port == port && !kernel.receiver)
            .unwrap()
            .words;
        let rx = &kernels
            .iter()
            .find(|kernel| kernel.port == port && kernel.receiver)
            .unwrap()
            .words;
        let state = hardware::status(device, port)?;
        let mut errors = failures(config, shape, port, tx, rx);
        errors.extend(fec_errors(&state, fec, config.settings.fec));
        for name in ["tx_foreign_source_frames", "rx_cut_frames"] {
            if counter(&state, name) != 0 {
                errors.push(name.into());
            }
        }
        let expected_filtered = if config.rejects_frames() && config.receives(port) {
            u64::from(shape.frames)
        } else {
            0
        };
        if counter(&state, "rx_filtered_frames") != expected_filtered {
            errors.push("address filter count".into());
        }
        let expected_tx_oversize = if config.expect_oversize && config.sends(port) {
            u64::from(shape.frames)
        } else {
            0
        };
        let expected_rx_errors =
            if (config.expect_oversize || config.expect_rx_oversize) && config.receives(port) {
                u64::from(shape.frames)
            } else {
                0
            };
        if counter(&state, "tx_oversize_frames") != expected_tx_oversize
            || counter(&state, "application_rx_error_frames") != expected_rx_errors
        {
            errors.push("oversize or receive error count".into());
        }
        if config.receives(port)
            && (counter(&state, "rx_dropped_frames") != 0) != config.expect_loss
        {
            errors.push("receive FIFO drop expectation".into());
        }
        if config.expect_pause {
            if config.receives(port) && counter(&state, "pause_requests") == 0 {
                errors.push("no pause request".into());
            }
            if config.sends(port)
                && (counter(&state, "tx_pauses") == 0 || counter(&state, "tx_paused_cycles") == 0)
            {
                errors.push("no honored pause".into());
            }
        }
        if !config.settings.tx_pause && counter(&state, "pause_requests") != 0 {
            errors.push("pause requests while generation is disabled".into());
        }
        if !config.settings.rx_pause
            && (counter(&state, "tx_pauses") != 0 || counter(&state, "tx_paused_cycles") != 0)
        {
            errors.push("honored pause while reception is disabled".into());
        }
        let ok = errors.is_empty();
        passed &= ok;
        if !ok {
            eprintln!("Kernel status for port {port}.");
            eprint!(
                "{}",
                terminal::table(
                    ["Word", "TX", "RX"],
                    tx.iter().zip(rx).enumerate().map(|(index, (tx, rx))| [
                        index.to_string(),
                        tx.to_string(),
                        rx.to_string()
                    ])
                )
            );
        }
        let elapsed = pair(rx, 14).saturating_sub(pair(rx, 12)) + 1;
        let gbps = pair(rx, 3) as f64 * 8.0 * hz / elapsed as f64 / 1e9;
        let ns = 1e9 / hz;
        let payload_bytes = u64::from(shape.message_bytes) * u64::from(shape.packets);
        let rx_seconds = elapsed as f64 / hz;
        let complete_message_rx =
            shape.message_bytes != 0 && rx[0] == shape.frames && errors.is_empty();
        let payload_gbps = if complete_message_rx {
            payload_bytes as f64 * 8.0 / rx_seconds / 1e9
        } else {
            0.0
        };
        let messages_per_second = if complete_message_rx {
            f64::from(shape.packets) / rx_seconds
        } else {
            0.0
        };
        let tx_seconds = pair(tx, 9).max(1) as f64 / hz;
        let tx_payload_gbps = if shape.message_bytes != 0 && config.sends(port) && errors.is_empty()
        {
            payload_bytes as f64 * 8.0 / tx_seconds / 1e9
        } else {
            0.0
        };
        let mean = if tx[11] == 0 {
            0.0
        } else {
            pair(tx, 15) as f64 * ns / f64::from(tx[11])
        };
        write!(csv, "{},{iteration},{port},{},{},{},{},{},{},{},{},{hz:.0},{},{},{},{gbps:.6},{},{},{},{},{},{},{},{},{},{},{},{:.3},{mean:.3},{:.3},{:#x},{:#x}",
            config.mode, peer(port), shape.size, shape.packets, shape.message_bytes, shape.message_frames,
            if config.rejects_frames() { 0 } else { shape.frames },
            config.pause, config.rx_interval, tx[0], rx[0], pair(rx, 3), rx[9], rx[10], rx[6], rx[7], rx[8], rx[5], rx[21], rx[18],
            pair(tx, 3), tx[11], tx[12], f64::from(tx[13]) * ns, f64::from(tx[14]) * ns, state.rx_phy, state.tx_mac)?;
        for value in &state.counters {
            write!(csv, ",{value}")?;
        }
        write!(csv, ",{payload_gbps:.6},{messages_per_second:.3},{tx_payload_gbps:.6},{},{},{},{:#x},{:#x},{},{},{}",
            fec.codewords, fec.corrected, fec.uncorrectable, fec.phy_history, fec.fec_history,
            config.filter_case, config.group_index, config.recover_port.map_or_else(String::new, |port| port.to_string()))?;
        writeln!(
            csv,
            ",{},{},{},{},{},{},{},{},{:012x},{},{},{ok}",
            state.fec,
            state.fec == Fec::Rs544,
            config.settings.rx_pause,
            config.settings.tx_pause,
            config.settings.pause_quanta,
            config.settings.pause_refresh,
            config.settings.max_frame,
            config.settings.rx_max_frame,
            config.source_address(port),
            stale.frames,
            stale.bytes
        )?;
        delivery.push([
            port.to_string(),
            peer(port).to_string(),
            tx[0].to_string(),
            rx[0].to_string(),
            (if config.receives(port) && !config.rejects_frames() {
                shape.frames
            } else {
                0
            })
            .to_string(),
            fec.corrected.to_string(),
            fec.uncorrectable.to_string(),
            ok.to_string(),
            errors.join(", "),
        ]);
        performance.push([
            port.to_string(),
            shape.size.to_string(),
            shape.message_bytes.to_string(),
            format!("{gbps:.3}"),
            format!("{payload_gbps:.3}"),
            format!("{mean:.1}"),
        ]);
    }
    eprintln!("Delivery results.");
    eprint!(
        "{}",
        terminal::table(
            [
                "Port",
                "Peer",
                "TX frames",
                "RX frames",
                "Expected RX",
                "FEC corrected",
                "FEC uncorrectable",
                "Passed",
                "Errors"
            ],
            delivery
        )
    );
    eprintln!("Performance results.");
    eprint!(
        "{}",
        terminal::table(
            [
                "Port",
                "Frame bytes",
                "Message bytes",
                "RX frame Gbit/s",
                "RX payload Gbit/s",
                "Mean latency ns"
            ],
            performance
        )
    );
    csv.flush()?;
    Ok(passed)
}

fn usage() {
    println!(
        "ethernetflow-bench DEVICE [OPTIONS]
  --ports 0,1,2,3                 Select complete cable pairs.
  --mode unicast|bidir|latency     Unicast sends from port 0 to 2 and from port 1 to 3.
  --sizes 64,1500,9000             Frame bytes excluding FCS.
  --packets 10000                 Comma separated frame or message counts.
  --messages BYTES                Comma separated message payload sizes.
  --iterations 1
  --soak-seconds SECONDS          Repeat bursts without resetting links.
  --reuse-links                   Reuse initialized links without resetting or recovering them.
  --filter-case CASE              Select unicast, broadcast, broadcast_drop, wrong_unicast,
                                 promiscuous, multicast_joined, multicast_missing,
                                 multicast_all or multicast_removed.
  --group-index INDEX             Select the multicast table entry for membership tests.
  --recover-port PORT             Test GT receive reset and core recovery before traffic.
  --pause off|global|0..7          Default priority is three.
  --fec rs544|none                Configure native TX and RX FEC on both cable ends.
  --rx-pause on|off --tx-pause on|off
  --pause-quanta 65535 --pause-refresh 32767
  --max-frame 9216                TX limit excluding FCS, maximum 9596.
  --rx-max-frame 9600             RX limit including FCS, range 177 to 9600.
  --address 02:00:00:00:00:01      Source address for port zero, other ports add their index.
  --filter on|off --broadcast on|off --all-groups on|off --groups MAC,...|none
  --rx-interval 1 --rx-delay-ms 0
  --gap-frames 0 --gap-cycles 1024
  --expect-pause --expect-loss    Select the required congestion result.
  --expect-oversize               Require truncated and marked frames.
  --expect-rx-oversize            Require native RX truncation with TX within its limit.
  --drain-idle-ms 50              Drain receivers before each measurement.
  --idle-timeout-ms 1000 --timeout-ms 30000 --link-timeout-ms 30000
  --csv results.csv
  --check-link                    Initialize and check links without traffic.
  --dry-run                       Validate the case plan without hardware."
    );
}

fn run() -> Result<bool> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    if args.is_empty() || args.iter().any(|arg| arg == "--help" || arg == "-h") {
        usage();
        return Ok(true);
    }
    let config = Config::parse(&args)?;
    let mut shapes = Vec::new();
    for &size in &config.sizes {
        for &packets in &config.packets {
            for &message in &config.messages {
                let shape = Shape::new(size, packets, message)?;
                config.validate_shape(shape)?;
                shapes.push(shape);
            }
        }
    }
    if config.dry_run {
        print!(
            "{}",
            terminal::fields([
                ("Device", config.device.to_string()),
                ("Ports", format!("{:?}", config.ports)),
                ("Mode", config.mode.clone()),
                ("Iterations", config.iterations.to_string()),
                ("Pause", config.pause.clone()),
                ("RX interval", config.rx_interval.to_string()),
                ("RX delay ms", config.rx_delay_ms.to_string()),
                ("Gap frames", config.gap_frames.to_string()),
                ("Gap cycles", config.gap_cycles.to_string()),
                ("Idle timeout ms", config.idle_ms.to_string()),
                ("Drain idle ms", config.drain_idle_ms.to_string()),
                ("Host timeout ms", config.timeout_ms.to_string()),
                ("Link timeout ms", config.link_timeout_ms.to_string()),
                ("Expect pause", config.expect_pause.to_string()),
                ("Expect loss", config.expect_loss.to_string()),
                ("Expect oversize", config.expect_oversize.to_string()),
                ("Expect RX oversize", config.expect_rx_oversize.to_string()),
                ("Soak seconds", config.soak_seconds.to_string()),
                ("Reuse links", config.reuse_links.to_string()),
                ("Filter case", config.filter_case.clone()),
                ("Group index", config.group_index.to_string()),
                (
                    "Recovery port",
                    config
                        .recover_port
                        .map_or_else(|| "none".into(), |port| port.to_string())
                ),
                ("Check link", config.check_link.to_string()),
                ("Dry run", config.dry_run.to_string()),
                ("CSV", config.csv.clone()),
            ])
        );
        print!("{}", output::settings(&config.settings));
        print!(
            "{}",
            terminal::table(
                [
                    "Frame bytes",
                    "Packets",
                    "Message bytes",
                    "Message frames",
                    "Frames",
                    "Last frame bytes"
                ],
                shapes.iter().map(|shape| [
                    shape.size.to_string(),
                    shape.packets.to_string(),
                    shape.message_bytes.to_string(),
                    shape.message_frames.to_string(),
                    shape.frames.to_string(),
                    shape.last_bytes.to_string()
                ])
            )
        );
        return Ok(true);
    }
    let tlkm = TLKM::new()?;
    let mut device = tlkm.device_alloc(config.device, &HashMap::new())?;
    for port in 0..4 {
        for receiver in [false, true] {
            if device.num_pes(kernel_id(port, receiver)) != 1 {
                return Err(invalid("Load the GT recovery benchmark image with identifiers 3001 through 3008, the required kernels are missing or duplicated."));
            }
        }
    }
    device.change_access(tlkm_access::TlkmAccessExclusive)?;
    let hz = f64::from(device.design_frequency_mhz()?) * 1e6;
    if !hz.is_finite() || hz <= 0.0 {
        return Err(invalid(
            "The image has no valid application clock frequency.",
        ));
    }
    eprint!(
        "{}",
        terminal::fields([
            ("Device", config.device.to_string()),
            ("Ports", format!("{:?}", config.ports)),
            ("Application clock Hz", format!("{hz:.0}")),
            ("Image timestamp", device.status().timestamp.to_string()),
            ("Image versions", format!("{:?}", device.status().versions)),
        ])
    );
    let result = run_benchmarks(&device, &config, hz, &shapes);
    if !matches!(result, Ok(true)) {
        failure_diagnostics(&device, &config.ports);
    }
    result
}

fn run_benchmarks(device: &Device, config: &Config, hz: f64, shapes: &[Shape]) -> Result<bool> {
    if config.check_link {
        initialize(device, config)?;
        for &port in &config.ports {
            if !config.reuse_links {
                hardware::begin_fec_monitoring(device, port)?;
            }
            println!("Port {port} is paired with port {}.", peer(port));
            print!("{}", output::status(port, &hardware::status(device, port)?));
        }
        std::thread::sleep(Duration::from_millis(50));
        check_fec(device, config, "link_ready")?;
        return Ok(true);
    }
    let file = File::options()
        .write(true)
        .create_new(true)
        .open(&config.csv)?;
    let mut csv = BufWriter::new(file);
    write_header(&mut csv)?;
    let mut kernels = Vec::new();
    for &port in &config.ports {
        for receiver in [false, true] {
            kernels.push(Kernel::new(&device, port, receiver)?);
        }
    }
    if config.soak_seconds > 0 {
        initialize(device, config)?;
        if !config.reuse_links {
            for &port in &config.ports {
                hardware::begin_fec_monitoring(device, port)?;
            }
        }
        let started = Instant::now();
        let mut iteration = 0;
        while started.elapsed() < Duration::from_secs(config.soak_seconds) {
            eprintln!("Soak progress.");
            eprint!(
                "{}",
                terminal::table(
                    ["Iteration", "Elapsed seconds", "Target seconds"],
                    [[
                        iteration.to_string(),
                        format!("{:.1}", started.elapsed().as_secs_f64()),
                        config.soak_seconds.to_string(),
                    ]]
                )
            );
            if !measure(
                device,
                config,
                &mut kernels,
                shapes[0],
                iteration,
                hz,
                &mut csv,
                false,
            )? {
                return Ok(false);
            }
            iteration += 1;
        }
        eprintln!("Soak completed.");
        eprint!(
            "{}",
            terminal::table(
                ["Iterations", "Elapsed seconds"],
                [[
                    iteration.to_string(),
                    format!("{:.1}", started.elapsed().as_secs_f64()),
                ]]
            )
        );
        return Ok(true);
    }
    let mut initialize_link = true;
    for &shape in shapes {
        for iteration in 0..config.iterations {
            if !measure(
                device,
                config,
                &mut kernels,
                shape,
                iteration,
                hz,
                &mut csv,
                initialize_link,
            )? {
                return Ok(false);
            }
            initialize_link = false;
        }
    }
    Ok(true)
}

fn main() {
    let result = run();
    let reload_required = RELOAD_REQUIRED.load(Ordering::Relaxed);
    match result {
        Ok(true) => {}
        Ok(false) => std::process::exit(if reload_required { 3 } else { 2 }),
        Err(error) => {
            eprintln!("{error}");
            std::process::exit(if reload_required { 3 } else { 1 });
        }
    }
}
