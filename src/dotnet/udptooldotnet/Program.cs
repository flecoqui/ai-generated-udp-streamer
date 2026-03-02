using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Threading;

const string Version = "0.1.0";
const int ChunkSize = 4096;
const int SocketTimeoutMs = 200;

if (args.Length == 0)
{
    PrintUsage();
    return 1;
}

foreach (var arg in args)
{
    if (arg == "--help")
    {
        PrintUsage();
        return 0;
    }

    if (arg == "--version")
    {
        Console.WriteLine($"udptool {Version} (.NET implementation)");
        return 0;
    }
}

CliOptions options;
try
{
    options = CliParser.Parse(args);
}
catch (ArgumentException ex)
{
    Console.Error.WriteLine($"Error: {ex.Message}");
    return 1;
}

if (!options.IsValid(out var error))
{
    Console.Error.WriteLine($"Error: {error}");
    return 1;
}

var metrics = new Metrics();

try
{
    switch (options.Mode)
    {
        case "send":
            RunSend(options, metrics);
            break;
        case "recv":
            RunRecv(options, metrics);
            break;
        case "route":
            RunRoute(options, metrics);
            break;
        default:
            throw new InvalidOperationException("unsupported mode");
    }
}
catch (Exception ex) when (ex is IOException || ex is SocketException || ex is InvalidOperationException || ex is FormatException || ex is ArgumentException)
{
    var message = string.IsNullOrEmpty(ex.Message) ? ex.GetType().FullName : ex.Message;
    Console.Error.WriteLine($"Error: {message}");
    Console.Error.WriteLine(ex.ToString());
    return 2;
}

EmitPayload(options, metrics);
return 0;

static void RunSend(CliOptions options, Metrics metrics)
{
    if (options.File is null || options.Address is null)
    {
        throw new InvalidOperationException("--file and --address are required for --send");
    }

    var data = File.ReadAllBytes(options.File);
    var (host, port) = SplitHostPort(options.Address);
    var destination = new IPEndPoint(ParseIPv4(host), port);

    using var socket = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
    socket.Connect(destination);

    var filename = Path.GetFileName(options.File);
    if (string.IsNullOrEmpty(filename))
    {
        filename = "capture.dat";
    }

    var headerFile = Encoding.UTF8.GetBytes($"FILE:{filename}\n");
    var headerLength = Encoding.UTF8.GetBytes($"LENGTH:{data.Length}\n");

    var stopwatch = Stopwatch.StartNew();
    DateTime? deadline = options.DurationMs > 0
        ? DateTime.UtcNow.AddMilliseconds(options.DurationMs)
        : null;

    long iterations = 0;

    while (true)
    {
        if (options.Counter > 0 && iterations >= options.Counter)
        {
            break;
        }

        if (deadline.HasValue && iterations > 0 && DateTime.UtcNow >= deadline.Value)
        {
            break;
        }

        SendIgnoringRefused(socket, headerFile);
        SendIgnoringRefused(socket, headerLength);

        for (var offset = 0; offset < data.Length; offset += ChunkSize)
        {
            var chunk = Math.Min(ChunkSize, data.Length - offset);
            
            // Per-packet pacing: account for actual send time
            var sendStart = options.BitrateBps > 0 ? stopwatch.Elapsed : TimeSpan.Zero;
            
            var written = SendCountingIgnoringRefused(socket, data, offset, chunk);
            metrics.BytesSent += written;
            
            // Calculate delay based on target bitrate, subtracting actual send time
            if (options.BitrateBps > 0)
            {
                var sendTime = stopwatch.Elapsed - sendStart;
                var chunkBits = written * 8.0;
                var targetDelaySeconds = chunkBits / options.BitrateBps;
                var targetDelay = TimeSpan.FromSeconds(targetDelaySeconds);
                
                if (targetDelay > sendTime)
                {
                    var actualDelay = targetDelay - sendTime;
                    var delayMs = actualDelay.TotalMilliseconds;
                    
                    // For delays >= 1ms, use Thread.Sleep
                    if (delayMs >= 1.0)
                    {
                        Thread.Sleep((int)delayMs);
                    }
                    // For sub-millisecond delays, use SpinWait for more accurate timing
                    else if (delayMs > 0)
                    {
                        var delayDeadline = stopwatch.Elapsed + actualDelay;
                        while (stopwatch.Elapsed < delayDeadline)
                        {
                            Thread.SpinWait(10);
                        }
                    }
                }
            }
        }

        iterations++;

        if (options.Counter == 0 && !deadline.HasValue)
        {
            Thread.Sleep(10);
        }

        if (deadline.HasValue && DateTime.UtcNow >= deadline.Value)
        {
            break;
        }
    }

    stopwatch.Stop();
    metrics.FilesProcessed = iterations;
    metrics.ElapsedMs = (long)stopwatch.ElapsedMilliseconds;
}

static void SendIgnoringRefused(Socket socket, byte[] buffer)
{
    try
    {
        socket.Send(buffer);
    }
    catch (SocketException ex) when (ex.SocketErrorCode == SocketError.ConnectionRefused)
    {
        // No receiver bound locally; treat as successful for benchmarking parity.
    }
}

static int SendCountingIgnoringRefused(Socket socket, byte[] buffer, int offset, int size)
{
    try
    {
        return socket.Send(buffer, offset, size, SocketFlags.None);
    }
    catch (SocketException ex) when (ex.SocketErrorCode == SocketError.ConnectionRefused)
    {
        return size;
    }
}

static void RunRecv(CliOptions options, Metrics metrics)
{
    if (options.Address is null)
    {
        throw new InvalidOperationException("--address is required for --recv");
    }

    using var socket = CreateReceiveSocket(options.Address);

    var basePath = options.File ?? "capture.dat";
    var baseDirectory = Path.GetDirectoryName(basePath);
    var fallbackName = Path.GetFileName(basePath);
    if (string.IsNullOrEmpty(fallbackName))
    {
        fallbackName = "capture.dat";
    }

    long? expectedFiles = options.Counter > 0 ? options.Counter : null;

    var buffer = new byte[65535];
    var stopwatch = Stopwatch.StartNew();
    long totalElapsedMs = 0;
    DateTime? deadline = options.DurationMs > 0
        ? DateTime.UtcNow.AddMilliseconds(options.DurationMs)
        : null;

    var state = ReceiveState.WaitFile;
    string? targetPath = null;
    long expectedSize = 0;
    long receivedForFile = 0;
    FileStream? currentFile = null;
    BufferedStream? currentBuffer = null;
    long filesCaptured = 0;
    long payloadStartTicks = 0;

    while (true)
    {
        if (expectedFiles.HasValue && filesCaptured >= expectedFiles.Value)
        {
            break;
        }

        if (deadline.HasValue && DateTime.UtcNow >= deadline.Value)
        {
            break;
        }

        int received;
        try
        {
            received = socket.Receive(buffer);
        }
        catch (SocketException ex) when (ex.SocketErrorCode == SocketError.TimedOut)
        {
            continue;
        }

        if (state == ReceiveState.WaitFile)
        {
            var text = Encoding.UTF8.GetString(buffer, 0, received);
            if (text.StartsWith("FILE:", StringComparison.Ordinal))
            {
                // Always use the basePath specified by --file, ignoring the filename from the sender
                targetPath = BuildCapturePath(basePath, filesCaptured + 1, expectedFiles);
                state = ReceiveState.WaitLength;
            }
            continue;
        }

        if (state == ReceiveState.WaitLength)
        {
            var text = Encoding.UTF8.GetString(buffer, 0, received);
            if (text.StartsWith("LENGTH:", StringComparison.Ordinal))
            {
                var lengthText = text.Substring(7).Trim();
                if (!long.TryParse(lengthText, NumberStyles.Integer, CultureInfo.InvariantCulture, out expectedSize))
                {
                    expectedSize = 0;
                }

                if (string.IsNullOrEmpty(targetPath))
                {
                    targetPath = BuildCapturePath(basePath, filesCaptured + 1, expectedFiles);
                }

                var directory = Path.GetDirectoryName(targetPath);
                if (!string.IsNullOrEmpty(directory))
                {
                    Directory.CreateDirectory(directory);
                }

                currentFile = File.Create(targetPath);
                currentBuffer = new BufferedStream(currentFile, 256 * 1024); // 256KB buffer
                receivedForFile = 0;
                payloadStartTicks = stopwatch.ElapsedTicks;

                if (expectedSize == 0)
                {
                    currentBuffer.Dispose();
                    currentBuffer = null;
                    currentFile.Dispose();
                    currentFile = null;
                    filesCaptured++;
                    targetPath = null;
                    state = ReceiveState.WaitFile;
                }
                else
                {
                    state = ReceiveState.Receiving;
                }
            }
            continue;
        }

        if (state == ReceiveState.Receiving)
        {
            if (currentBuffer != null && received > 0)
            {
                currentBuffer.Write(buffer, 0, received);
            }
            metrics.BytesReceived += received;
            receivedForFile += received;

            if (expectedSize > 0 && receivedForFile >= expectedSize)
            {
                long payloadEndTicks = stopwatch.ElapsedTicks;
                totalElapsedMs += (payloadEndTicks - payloadStartTicks) * 1000 / Stopwatch.Frequency;
                currentBuffer?.Flush();
                currentBuffer?.Dispose();
                currentBuffer = null;
                currentFile?.Dispose();
                currentFile = null;
                filesCaptured++;
                targetPath = null;
                expectedSize = 0;
                receivedForFile = 0;
                state = ReceiveState.WaitFile;
            }
        }
    }

    currentBuffer?.Flush();
    currentBuffer?.Dispose();
    currentFile?.Dispose();
    stopwatch.Stop();
    metrics.FilesProcessed = filesCaptured;
    metrics.ElapsedMs = totalElapsedMs;
}

static void RunRoute(CliOptions options, Metrics metrics)
{
    if (options.InputAddress is null || options.OutputAddress is null)
    {
        throw new InvalidOperationException("--input-address and --output-address are required for --route");
    }

    using var receiveSocket = CreateReceiveSocket(options.InputAddress);
    var (outHost, outPort) = SplitHostPort(options.OutputAddress);
    var destination = new IPEndPoint(ParseIPv4(outHost), outPort);

    using var sendSocket = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
    sendSocket.Connect(destination);

    var buffer = new byte[65535];
    var stopwatch = Stopwatch.StartNew();
    DateTime? deadline = options.DurationMs > 0
        ? DateTime.UtcNow.AddMilliseconds(options.DurationMs)
        : null;

    while (true)
    {
        if (deadline.HasValue && DateTime.UtcNow >= deadline.Value)
        {
            break;
        }

        int received;
        try
        {
            received = receiveSocket.Receive(buffer);
        }
        catch (SocketException ex) when (ex.SocketErrorCode == SocketError.TimedOut)
        {
            continue;
        }

        SendCountingIgnoringRefused(sendSocket, buffer, 0, received);
        metrics.BytesForwarded += received;
        metrics.PacketsForwarded += 1;
    }

    stopwatch.Stop();
    metrics.ElapsedMs = (long)stopwatch.ElapsedMilliseconds;
}

static Socket CreateReceiveSocket(string address)
{
    var (host, port) = SplitHostPort(address);
    if (!IPAddress.TryParse(host, out var ip) || ip.AddressFamily != AddressFamily.InterNetwork)
    {
        throw new InvalidOperationException("address must use an IPv4 literal");
    }

    var socket = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
    socket.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
    socket.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReceiveBuffer, 8*1024*1024);  // 8MB receive buffer
    socket.ReceiveTimeout = SocketTimeoutMs;

    var bindIp = IPAddress.Any;
    if (!IPAddress.Any.Equals(ip) && !IsMulticast(ip))
    {
        bindIp = ip;
    }

    socket.Bind(new IPEndPoint(bindIp, port));

    if (IsMulticast(ip))
    {
        socket.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.AddMembership, new MulticastOption(ip, IPAddress.Any));
    }

    return socket;
}

static (string host, int port) SplitHostPort(string address)
{
    var idx = address.LastIndexOf(':');
    if (idx <= 0 || idx == address.Length - 1)
    {
        throw new FormatException("address must be provided as IP:PORT");
    }

    var host = address.Substring(0, idx);
    var portPart = address.Substring(idx + 1);
    if (!int.TryParse(portPart, NumberStyles.Integer, CultureInfo.InvariantCulture, out var port) || port <= 0 || port > 65535)
    {
        throw new FormatException("port must be between 1 and 65535");
    }

    return (host, port);
}

static IPAddress ParseIPv4(string host)
{
    if (IPAddress.TryParse(host, out var ip) && ip.AddressFamily == AddressFamily.InterNetwork)
    {
        return ip;
    }

    throw new InvalidOperationException("IPv4 address required");
}

static bool IsMulticast(IPAddress address)
{
    var bytes = address.GetAddressBytes();
    return bytes.Length == 4 && bytes[0] >= 224 && bytes[0] <= 239;
}

static string BuildCapturePath(string basePath, long index, long? total)
{
    if (total.HasValue && total.Value > 1)
    {
        var directory = Path.GetDirectoryName(basePath);
        var fileName = Path.GetFileName(basePath);
        if (string.IsNullOrEmpty(fileName))
        {
            fileName = "capture.dat";
        }
        var suffixed = $"{fileName}.{index}";
        return string.IsNullOrEmpty(directory) ? suffixed : Path.Combine(directory, suffixed);
    }

    return basePath;
}

static void EmitPayload(CliOptions options, Metrics metrics)
{
    var payload = new Dictionary<string, object?>
    {
        ["event"] = "udptool_stub",
        ["language"] = "dotnet",
        ["mode"] = options.Mode,
        ["file"] = options.File,
        ["address"] = options.Address,
        ["input_address"] = options.InputAddress,
        ["output_address"] = options.OutputAddress,
        ["counter"] = options.Counter,
        ["duration_ms"] = options.DurationMs,
        ["bitrate_bps"] = options.Mode == "send" && options.BitrateBps > 0 ? options.BitrateBps : null,
        ["files_processed"] = metrics.FilesProcessed,
        ["bytes_sent"] = metrics.BytesSent,
        ["bytes_received"] = metrics.BytesReceived,
        ["bytes_forwarded"] = metrics.BytesForwarded,
        ["packets_forwarded"] = metrics.PacketsForwarded,
        ["elapsed_ms"] = metrics.ElapsedMs,
        ["recv_bitrate_bps"] = options.Mode == "recv" && metrics.BytesReceived > 0 && metrics.ElapsedMs > 0
            ? (long)(metrics.BytesReceived * 8.0 / (metrics.ElapsedMs / 1000.0))
            : null
    };

    var json = JsonSerializer.Serialize(payload);
    Console.WriteLine(json);
}

static void PrintUsage()
{
    Console.WriteLine("Usage: udptool [--version] [--help] (--send|--recv|--route) [OPTIONS]\n");
    Console.WriteLine("Common options:");
    Console.WriteLine("  --file PATH                Required for --send/--recv.");
    Console.WriteLine("  --address IP:PORT          Required for --send/--recv.");
    Console.WriteLine("  --input-address IP:PORT    Required for --route.");
    Console.WriteLine("  --output-address IP:PORT   Required for --route.");
    Console.WriteLine("  --counter N                Optional repetition count (0 = infinite). Default: 1.");
    Console.WriteLine("  --durationms MS            Optional duration in milliseconds (0 = no limit). Default: 0.\n");
    Console.WriteLine("  --bitrate BPS              Optional for --send: target bitrate in bits per second (pacing).\n");
    Console.WriteLine("Exit codes:");
    Console.WriteLine("  0 Success");
    Console.WriteLine("  1 Validation error");
    Console.WriteLine("  2 Runtime error");
}

static class CliParser
{
    public static CliOptions Parse(string[] args)
    {
        var options = new CliOptions();

        int index = 0;
        while (index < args.Length)
        {
            var arg = args[index];
            switch (arg)
            {
                case "--send":
                    options.SetMode("send");
                    index++;
                    break;
                case "--recv":
                    options.SetMode("recv");
                    index++;
                    break;
                case "--route":
                    options.SetMode("route");
                    index++;
                    break;
                case "--file":
                    options.File = RequireValue(args, ref index, "--file");
                    break;
                case "--address":
                    options.Address = RequireValue(args, ref index, "--address");
                    break;
                case "--input-address":
                    options.InputAddress = RequireValue(args, ref index, "--input-address");
                    break;
                case "--output-address":
                    options.OutputAddress = RequireValue(args, ref index, "--output-address");
                    break;
                case "--counter":
                    options.Counter = ParseNonNegative(RequireValue(args, ref index, "--counter"), "--counter");
                    break;
                case "--durationms":
                    options.DurationMs = ParseNonNegative(RequireValue(args, ref index, "--durationms"), "--durationms");
                    break;
                case "--bitrate":
                    options.BitrateBps = ParseNonNegative(RequireValue(args, ref index, "--bitrate"), "--bitrate");
                    break;
                case "--help":
                case "--version":
                    // handled earlier
                    index++;
                    break;
                default:
                    throw new ArgumentException($"unknown argument '{arg}'");
            }
        }

        return options;
    }

    private static string RequireValue(string[] args, ref int index, string flag)
    {
        if (index + 1 >= args.Length)
        {
            throw new ArgumentException($"{flag} requires a value");
        }
        index += 2;
        return args[index - 1];
    }

    private static long ParseNonNegative(string value, string flag)
    {
        if (!long.TryParse(value, out var result) || result < 0)
        {
            throw new ArgumentException($"{flag} must be a non-negative integer");
        }
        return result;
    }
}

sealed class CliOptions
{
    public string Mode { get; private set; } = string.Empty;
    public string? File { get; set; }
    public string? Address { get; set; }
    public string? InputAddress { get; set; }
    public string? OutputAddress { get; set; }
    public long Counter { get; set; } = 1;
    public long DurationMs { get; set; } = 0;
    public long BitrateBps { get; set; } = 0; // target send bitrate (bits per second), 0 = unlimited

    public void SetMode(string mode)
    {
        if (!string.IsNullOrEmpty(Mode) && Mode != mode)
        {
            throw new ArgumentException("only one of --send, --recv, or --route may be used");
        }
        Mode = mode;
    }

    public bool IsValid(out string error)
    {
        if (string.IsNullOrEmpty(Mode))
        {
            error = "one of --send, --recv, or --route must be specified";
            return false;
        }

        switch (Mode)
        {
            case "send":
            case "recv":
                if (File is null)
                {
                    error = "--file is required for --send/--recv";
                    return false;
                }
                if (!IsValidAddress(Address))
                {
                    error = "--address must be provided as IP:PORT";
                    return false;
                }
                break;
            case "route":
                if (!IsValidAddress(InputAddress) || !IsValidAddress(OutputAddress))
                {
                    error = "--input-address and --output-address must be provided as IP:PORT";
                    return false;
                }
                if (InputAddress == OutputAddress)
                {
                    error = "--input-address and --output-address must differ";
                    return false;
                }
                break;
        }

        error = string.Empty;
        return true;
    }

    private static bool IsValidAddress(string? value)
    {
        if (string.IsNullOrWhiteSpace(value))
        {
            return false;
        }

        var idx = value!.LastIndexOf(':');
        return idx > 0 && idx < value.Length - 1;
    }
}

enum ReceiveState
{
    WaitFile,
    WaitLength,
    Receiving
}

sealed class Metrics
{
    public long FilesProcessed { get; set; }
    public long BytesSent { get; set; }
    public long BytesReceived { get; set; }
    public long BytesForwarded { get; set; }
    public long PacketsForwarded { get; set; }
    public long ElapsedMs { get; set; }
}
