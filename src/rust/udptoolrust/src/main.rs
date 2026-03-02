use serde::Serialize;
use socket2::{Domain, Protocol, Socket, Type};
use std::env;
use std::fs::{self, File};
use std::io::{self, Write};
use std::net::{Ipv4Addr, SocketAddrV4, UdpSocket};
use std::path::{Path, PathBuf};
use std::process;
use std::thread::sleep;
use std::time::{Duration, Instant};

const VERSION: &str = "0.1.0";
const CHUNK_SIZE: usize = 4096;
const SOCKET_TIMEOUT_MS: u64 = 200;

#[derive(Debug, PartialEq)]
enum Mode {
    None,
    Send,
    Recv,
    Route,
}

impl Default for Mode {
    fn default() -> Self {
        Mode::None
    }
}

#[derive(Serialize)]
struct Payload<'a> {
    event: &'static str,
    language: &'static str,
    mode: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    file: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    address: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    input_address: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    output_address: Option<&'a str>,
    counter: i64,
    duration_ms: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    files_processed: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    bytes_sent: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    bytes_received: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    bytes_forwarded: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    packets_forwarded: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    elapsed_ms: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    bitrate_bps: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    recv_bitrate_bps: Option<i64>,
}

impl Mode {
    fn as_str(&self) -> &'static str {
        match self {
            Mode::Send => "send",
            Mode::Recv => "recv",
            Mode::Route => "route",
            Mode::None => "unknown",
        }
    }
}

#[derive(Default)]
struct Options {
    mode: Mode,
    file: Option<String>,
    address: Option<String>,
    input_address: Option<String>,
    output_address: Option<String>,
    counter: i64,
    duration_ms: i64,
    bitrate_bps: i64,
}

#[derive(Default, Clone, Copy)]
struct Metrics {
    files_processed: i64,
    bytes_sent: i64,
    bytes_received: i64,
    bytes_forwarded: i64,
    packets_forwarded: i64,
    elapsed_ms: i64,
}

fn usage() {
    println!("Usage: udptool [--version] [--help] (--send|--recv|--route) [OPTIONS]\n");
    println!("Common options:");
    println!("  --file PATH                Required for --send/--recv.");
    println!("  --address IP:PORT          Required for --send/--recv.");
    println!("  --input-address IP:PORT    Required for --route.");
    println!("  --output-address IP:PORT   Required for --route.");
    println!("  --counter N                Optional repetition count (0 = infinite). Default: 1.");
    println!("  --durationms MS            Optional duration in milliseconds (0 = no limit). Default: 0.\n");
    println!("  --bitrate BPS              Optional for --send: target bitrate in bits per second (pacing).\n");
    println!("Exit codes:");
    println!("  0 Success");
    println!("  1 Validation error");
    println!("  2 Runtime error");
}

fn validate_address(value: &str) -> bool {
    if value.is_empty() {
        return false;
    }
    match value.rfind(':') {
        Some(idx) if idx > 0 && idx < value.len() - 1 => true,
        _ => false,
    }
}

fn parse_non_negative(value: &str, name: &str) -> Result<i64, String> {
    match value.parse::<i64>() {
        Ok(v) if v >= 0 => Ok(v),
        _ => Err(format!("--{} must be a non-negative integer", name)),
    }
}

fn parse_args() -> Result<Options, String> {
    let mut opts = Options {
        counter: 1,
        duration_ms: 0,
        bitrate_bps: 0,
        ..Default::default()
    };

    let mut iter = env::args().skip(1).peekable();

    while let Some(arg) = iter.next() {
        match arg.as_str() {
            "--help" => {
                usage();
                process::exit(0);
            }
            "--version" => {
                println!("udptool {} (Rust implementation)", VERSION);
                process::exit(0);
            }
            "--send" => {
                if opts.mode != Mode::None {
                    return Err(String::from(
                        "only one of --send, --recv, or --route may be used",
                    ));
                }
                opts.mode = Mode::Send;
            }
            "--recv" => {
                if opts.mode != Mode::None {
                    return Err(String::from(
                        "only one of --send, --recv, or --route may be used",
                    ));
                }
                opts.mode = Mode::Recv;
            }
            "--route" => {
                if opts.mode != Mode::None {
                    return Err(String::from(
                        "only one of --send, --recv, or --route may be used",
                    ));
                }
                opts.mode = Mode::Route;
            }
            "--file" => {
                let value = iter
                    .next()
                    .ok_or_else(|| String::from("--file requires a value"))?;
                opts.file = Some(value);
            }
            "--address" => {
                let value = iter
                    .next()
                    .ok_or_else(|| String::from("--address requires a value"))?;
                opts.address = Some(value);
            }
            "--input-address" => {
                let value = iter
                    .next()
                    .ok_or_else(|| String::from("--input-address requires a value"))?;
                opts.input_address = Some(value);
            }
            "--output-address" => {
                let value = iter
                    .next()
                    .ok_or_else(|| String::from("--output-address requires a value"))?;
                opts.output_address = Some(value);
            }
            "--counter" => {
                let value = iter
                    .next()
                    .ok_or_else(|| String::from("--counter requires a value"))?;
                opts.counter = parse_non_negative(&value, "counter")?;
            }
            "--durationms" => {
                let value = iter
                    .next()
                    .ok_or_else(|| String::from("--durationms requires a value"))?;
                opts.duration_ms = parse_non_negative(&value, "durationms")?;
            }
            "--bitrate" => {
                let value = iter
                    .next()
                    .ok_or_else(|| String::from("--bitrate requires a value"))?;
                opts.bitrate_bps = parse_non_negative(&value, "bitrate")?;
            }
            unknown => {
                return Err(format!("unknown argument '{}'", unknown));
            }
        }
    }

    match opts.mode {
        Mode::Send | Mode::Recv => {
            if opts.file.is_none() {
                return Err(String::from("--file is required for --send/--recv"));
            }
            let address = opts
                .address
                .as_ref()
                .ok_or_else(|| String::from("--address is required for --send/--recv"))?;
            if !validate_address(address) {
                return Err(String::from("--address must be provided as IP:PORT"));
            }
        }
        Mode::Route => {
            let input = opts
                .input_address
                .as_ref()
                .ok_or_else(|| String::from("--input-address is required for --route"))?;
            let output = opts
                .output_address
                .as_ref()
                .ok_or_else(|| String::from("--output-address is required for --route"))?;
            if !validate_address(input) || !validate_address(output) {
                return Err(String::from(
                    "--input-address and --output-address must be provided as IP:PORT",
                ));
            }
            if input == output {
                return Err(String::from(
                    "--input-address and --output-address must differ",
                ));
            }
        }
        Mode::None => {
            return Err(String::from(
                "one of --send, --recv, or --route must be specified",
            ));
        }
    }

    Ok(opts)
}

fn split_host_port(address: &str) -> Result<(Ipv4Addr, u16), String> {
    let parts: Vec<&str> = address.rsplitn(2, ':').collect();
    if parts.len() != 2 {
        return Err(format!("Invalid address: {}", address));
    }
    let port: u16 = parts[0]
        .parse()
        .map_err(|_| format!("Invalid port in address: {}", address))?;
    let host = parts[1]
        .parse::<Ipv4Addr>()
        .map_err(|_| format!("Invalid IPv4 address: {}", address))?;
    Ok((host, port))
}

fn is_multicast(addr: Ipv4Addr) -> bool {
    (224..=239).contains(&addr.octets()[0])
}

fn elapsed_ms(start: Instant) -> i64 {
    let duration = start.elapsed();
    (duration.as_secs() * 1000 + u64::from(duration.subsec_millis())) as i64
}

fn build_capture_path(base: &Path, index: i64, total: Option<i64>) -> PathBuf {
    if total.unwrap_or(0) > 1 {
        let mut filename = base
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("capture.dat")
            .to_string();
        filename.push('.');
        filename.push_str(&index.to_string());
        return base.with_file_name(filename);
    }
    base.to_path_buf()
}

fn create_receive_socket(address: &str) -> Result<UdpSocket, String> {
    let (host, port) = split_host_port(address)?;
    let any = Ipv4Addr::UNSPECIFIED;

    let socket = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP))
        .map_err(|e| format!("socket error: {}", e))?;
    socket
        .set_reuse_address(true)
        .map_err(|e| format!("set_reuse_address failed: {}", e))?;
    socket
        .set_recv_buffer_size(8 * 1024 * 1024)  // 8MB receive buffer
        .map_err(|e| format!("set_recv_buffer_size failed: {}", e))?;
    socket
        .set_read_timeout(Some(Duration::from_millis(SOCKET_TIMEOUT_MS)))
        .map_err(|e| format!("set_read_timeout failed: {}", e))?;

    let bind_ip = if host == any || is_multicast(host) {
        any
    } else {
        host
    };
    let bind_addr = SocketAddrV4::new(bind_ip, port);
    socket
        .bind(&bind_addr.into())
        .map_err(|e| format!("bind failed: {}", e))?;

    if is_multicast(host) {
        socket
            .join_multicast_v4(&host, &any)
            .map_err(|e| format!("join multicast failed: {}", e))?;
    }

    let udp: UdpSocket = socket.into();
    udp.set_read_timeout(Some(Duration::from_millis(SOCKET_TIMEOUT_MS)))
        .map_err(|e| format!("set_read_timeout failed: {}", e))?;
    Ok(udp)
}

fn run_send(opts: &Options) -> Result<Metrics, String> {
    let file_path = Path::new(opts.file.as_ref().unwrap());
    let data = fs::read(file_path).map_err(|e| format!("failed to read file: {}", e))?;
    let (dest_ip, dest_port) = split_host_port(opts.address.as_ref().unwrap())?;
    let destination = SocketAddrV4::new(dest_ip, dest_port);

    let socket = UdpSocket::bind("0.0.0.0:0").map_err(|e| format!("socket bind failed: {}", e))?;

    let filename = file_path
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or("capture.dat");
    let header_file = format!("FILE:{}\n", filename).into_bytes();
    let header_length = format!("LENGTH:{}\n", data.len()).into_bytes();

    let mut metrics = Metrics::default();
    let start = Instant::now();
    let deadline = if opts.duration_ms > 0 {
        Some(start + Duration::from_millis(opts.duration_ms as u64))
    } else {
        None
    };

    let mut iterations: i64 = 0;
    loop {
        if opts.counter > 0 && iterations >= opts.counter {
            break;
        }
        if let Some(limit) = deadline {
            if iterations > 0 && Instant::now() >= limit {
                break;
            }
        }

        socket
            .send_to(&header_file, destination)
            .map_err(|e| format!("send header failed: {}", e))?;
        socket
            .send_to(&header_length, destination)
            .map_err(|e| format!("send length failed: {}", e))?;

        for chunk in data.chunks(CHUNK_SIZE) {
            // Per-packet pacing: account for actual send time
            let send_start = if opts.bitrate_bps > 0 {
                Some(Instant::now())
            } else {
                None
            };
            
            let sent = socket
                .send_to(chunk, destination)
                .map_err(|e| format!("send payload failed: {}", e))?;
            metrics.bytes_sent += sent as i64;
            
            // Calculate delay based on target bitrate, subtracting actual send time
            if let Some(start_time) = send_start {
                let send_time = start_time.elapsed();
                let chunk_bits = (sent as f64) * 8.0;
                let target_delay_seconds = chunk_bits / (opts.bitrate_bps as f64);
                let target_delay = Duration::from_secs_f64(target_delay_seconds);
                
                if target_delay > send_time {
                    let actual_delay = target_delay - send_time;
                    
                    // For delays >= 1ms, use sleep to avoid burning CPU
                    if actual_delay >= Duration::from_millis(1) {
                        sleep(actual_delay);
                    } else if actual_delay > Duration::ZERO {
                        // For sub-millisecond delays, use busy-wait for precise timing
                        let deadline = Instant::now() + actual_delay;
                        while Instant::now() < deadline {
                            // Busy-wait (spin) for precise timing
                        }
                    }
                }
            }
        }

        iterations += 1;

        if opts.counter == 0 && deadline.is_none() {
            sleep(Duration::from_millis(10));
        }
        if let Some(limit) = deadline {
            if Instant::now() >= limit {
                break;
            }
        }
    }

    metrics.files_processed = iterations;
    metrics.elapsed_ms = elapsed_ms(start);
    Ok(metrics)
}

fn run_recv(opts: &Options) -> Result<Metrics, String> {
    let socket = create_receive_socket(opts.address.as_ref().unwrap())?;
    let base_path = opts
        .file
        .as_ref()
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("capture.dat"));

    let total_expected = if opts.counter > 0 {
        Some(opts.counter)
    } else {
        None
    };
    let mut metrics = Metrics::default();
    let start = Instant::now();
    let mut total_elapsed_ms: i64 = 0;
    let deadline = if opts.duration_ms > 0 {
        Some(start + Duration::from_millis(opts.duration_ms as u64))
    } else {
        None
    };

    enum State {
        WaitFile,
        WaitLength(PathBuf),
        Receiving {
            expected: i64,
            received: i64,
            file: File,
            payload_start: Instant,
        },
    }

    let mut state = State::WaitFile;
    let mut buffer = vec![0u8; 65535];

    loop {
        if let Some(limit) = deadline {
            if Instant::now() >= limit {
                break;
            }
        }
        if let Some(total) = total_expected {
            if metrics.files_processed >= total {
                break;
            }
        }

        match socket.recv(&mut buffer) {
            Ok(len) => {
                let data = &buffer[..len];
                match &mut state {
                    State::WaitFile => {
                        if data.starts_with(b"FILE:") {
                            // Always use the base_path specified by --file, ignoring the filename from the sender
                            let target = build_capture_path(
                                &base_path,
                                metrics.files_processed + 1,
                                total_expected,
                            );
                            state = State::WaitLength(target);
                        }
                    }
                    State::WaitLength(target) => {
                        if data.starts_with(b"LENGTH:") {
                            let length_str = String::from_utf8_lossy(&data[7..]).trim().to_string();
                            let expected = length_str.parse::<i64>().unwrap_or(0);
                            if let Some(parent) = target.parent() {
                                if let Err(e) = fs::create_dir_all(parent) {
                                    return Err(format!("failed to create directories: {}", e));
                                }
                            }
                            let file = File::create(target.as_path())
                                .map_err(|e| format!("failed to open output file: {}", e))?;
                            if expected == 0 {
                                drop(file);
                                metrics.files_processed += 1;
                                state = State::WaitFile;
                            } else {
                                let payload_start = Instant::now();
                                state = State::Receiving {
                                    expected,
                                    received: 0,
                                    file,
                                    payload_start,
                                };
                            }
                        }
                    }
                    State::Receiving {
                        expected,
                        received,
                        file,
                        payload_start,
                    } => {
                        file.write_all(data)
                            .map_err(|e| format!("failed to write output file: {}", e))?;
                        *received += len as i64;
                        metrics.bytes_received += len as i64;
                        if *expected > 0 && *received >= *expected {
                            let payload_end = Instant::now();
                            total_elapsed_ms += payload_end.duration_since(*payload_start).as_millis() as i64;
                            metrics.files_processed += 1;
                            state = State::WaitFile;
                        }
                    }
                }
            }
            Err(err) => {
                if err.kind() == io::ErrorKind::WouldBlock || err.kind() == io::ErrorKind::TimedOut
                {
                    continue;
                }
                return Err(format!("receive failed: {}", err));
            }
        }
    }

    metrics.elapsed_ms = total_elapsed_ms;
    Ok(metrics)
}

fn run_route(opts: &Options) -> Result<Metrics, String> {
    let recv_socket = create_receive_socket(opts.input_address.as_ref().unwrap())?;
    let (dest_ip, dest_port) = split_host_port(opts.output_address.as_ref().unwrap())?;
    let destination = SocketAddrV4::new(dest_ip, dest_port);

    let send_socket = UdpSocket::bind("0.0.0.0:0").map_err(|e| format!("bind failed: {}", e))?;

    let mut metrics = Metrics::default();
    let start = Instant::now();
    let deadline = if opts.duration_ms > 0 {
        Some(start + Duration::from_millis(opts.duration_ms as u64))
    } else {
        None
    };
    let mut buffer = vec![0u8; 65535];

    loop {
        if let Some(limit) = deadline {
            if Instant::now() >= limit {
                break;
            }
        }

        match recv_socket.recv(&mut buffer) {
            Ok(len) => {
                send_socket
                    .send_to(&buffer[..len], destination)
                    .map_err(|e| format!("forward failed: {}", e))?;
                metrics.bytes_forwarded += len as i64;
                metrics.packets_forwarded += 1;
            }
            Err(err) => {
                if err.kind() == io::ErrorKind::WouldBlock || err.kind() == io::ErrorKind::TimedOut
                {
                    continue;
                }
                return Err(format!("receive failed: {}", err));
            }
        }
    }

    metrics.elapsed_ms = elapsed_ms(start);
    Ok(metrics)
}

fn main() {
    if env::args().len() == 1 {
        usage();
        process::exit(1);
    }

    let opts = match parse_args() {
        Ok(o) => o,
        Err(err) => {
            eprintln!("Error: {}", err);
            process::exit(1);
        }
    };

    let metrics = match opts.mode {
        Mode::Send => run_send(&opts),
        Mode::Recv => run_recv(&opts),
        Mode::Route => run_route(&opts),
        Mode::None => Err(String::from("unsupported mode")),
    }
    .unwrap_or_else(|err| {
        eprintln!("Error: {}", err);
        process::exit(2);
    });

    let payload = Payload {
        event: "udptool_stub",
        language: "rust",
        mode: opts.mode.as_str(),
        file: opts.file.as_deref(),
        address: opts.address.as_deref(),
        input_address: opts.input_address.as_deref(),
        output_address: opts.output_address.as_deref(),
        counter: opts.counter,
        duration_ms: opts.duration_ms,
        files_processed: Some(metrics.files_processed),
        bytes_sent: Some(metrics.bytes_sent),
        bytes_received: Some(metrics.bytes_received),
        bytes_forwarded: Some(metrics.bytes_forwarded),
        packets_forwarded: Some(metrics.packets_forwarded),
        elapsed_ms: Some(metrics.elapsed_ms),
        bitrate_bps: if opts.mode == Mode::Send && opts.bitrate_bps > 0 { Some(opts.bitrate_bps) } else { None },
        recv_bitrate_bps: if opts.mode == Mode::Recv && metrics.bytes_received > 0 && metrics.elapsed_ms > 0 {
            let elapsed_seconds = metrics.elapsed_ms as f64 / 1000.0;
            Some((metrics.bytes_received as f64 * 8.0 / elapsed_seconds) as i64)
        } else {
            None
        },
    };

    match serde_json::to_string(&payload) {
        Ok(json) => println!("{}", json),
        Err(err) => {
            eprintln!("Error: failed to encode payload: {}", err);
            process::exit(2);
        }
    }
}
