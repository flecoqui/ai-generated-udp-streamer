package com.example.udptool;

import java.io.FileOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.net.DatagramPacket;
import java.net.DatagramSocket;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.MulticastSocket;
import java.net.PortUnreachableException;
import java.net.NetworkInterface;
import java.net.SocketException;
import java.net.SocketTimeoutException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.HashMap;
import java.util.Map;

public final class Main {
    private static final String VERSION = "0.1.0";
    private static final int CHUNK_SIZE = 4096;
    private static final int SOCKET_TIMEOUT_MS = 200;

    private Main() {
    }

    public static void main(String[] args) {
        if (args.length == 0) {
            printUsage();
            System.exit(1);
            return;
        }

        for (String arg : args) {
            if ("--help".equals(arg)) {
                printUsage();
                return;
            }
            if ("--version".equals(arg)) {
                System.out.printf("udptool %s (Java implementation)%n", VERSION);
                return;
            }
        }

        CliOptions options;
        try {
            options = CliParser.parse(args);
        } catch (IllegalArgumentException ex) {
            System.err.printf("Error: %s%n", ex.getMessage());
            System.exit(1);
            return;
        }

        if (!options.isValid()) {
            System.err.printf("Error: %s%n", options.getValidationError());
            System.exit(1);
            return;
        }

        Metrics metrics = new Metrics();

        try {
            switch (options.getMode()) {
                case "send" -> runSend(options, metrics);
                case "recv" -> runRecv(options, metrics);
                case "route" -> runRoute(options, metrics);
                default -> throw new IllegalStateException("unsupported mode");
            }
        } catch (IOException | RuntimeException ex) {
            String message = ex.getMessage();
            System.err.printf("Error: %s%n", message != null ? message : ex.getClass().getName());
            ex.printStackTrace(System.err);
            System.exit(2);
            return;
        }

        Map<String, Object> payload = new HashMap<>();
        payload.put("event", "udptool_stub");
        payload.put("language", "java");
        payload.put("mode", options.getMode());
        payload.put("file", options.getFile());
        payload.put("address", options.getAddress());
        payload.put("input_address", options.getInputAddress());
        payload.put("output_address", options.getOutputAddress());
        payload.put("counter", options.getCounter());
    payload.put("duration_ms", options.getDurationMs());
    payload.put("bitrate_bps", ("send".equals(options.getMode()) && options.getBitrateBps() > 0) ? options.getBitrateBps() : null);
        payload.put("files_processed", metrics.filesProcessed);
        payload.put("bytes_sent", metrics.bytesSent);
        payload.put("bytes_received", metrics.bytesReceived);
        payload.put("bytes_forwarded", metrics.bytesForwarded);
        payload.put("packets_forwarded", metrics.packetsForwarded);
        payload.put("elapsed_ms", metrics.elapsedMs);
        
        // Calculate reception bitrate for recv mode
        if ("recv".equals(options.getMode()) && metrics.bytesReceived > 0 && metrics.elapsedMs > 0) {
            double elapsedSeconds = metrics.elapsedMs / 1000.0;
            long recvBitrateBps = (long)(metrics.bytesReceived * 8.0 / elapsedSeconds);
            payload.put("recv_bitrate_bps", recvBitrateBps);
        } else {
            payload.put("recv_bitrate_bps", null);
        }

        System.out.println(JsonEncoder.encode(payload));
    }

    private static void runSend(CliOptions options, Metrics metrics) throws IOException {
        if (options.getFile() == null || options.getAddress() == null) {
            throw new IllegalStateException("--file and --address are required for --send");
        }

        Path filePath = Path.of(options.getFile());
        byte[] data = Files.readAllBytes(filePath);
        HostPort hostPort = splitHostPort(options.getAddress());
        InetAddress host = InetAddress.getByName(hostPort.host());
        InetSocketAddress destination = new InetSocketAddress(host, hostPort.port());

        try (DatagramSocket socket = new DatagramSocket()) {
            socket.connect(destination);

            String filename = filePath.getFileName() != null ? filePath.getFileName().toString() : "capture.dat";
            byte[] headerFile = ("FILE:" + filename + "\n").getBytes(StandardCharsets.UTF_8);
            byte[] headerLength = ("LENGTH:" + data.length + "\n").getBytes(StandardCharsets.UTF_8);

            long iterations = 0L;
            long deadlineNs = options.getDurationMs() > 0
                ? System.nanoTime() + options.getDurationMs() * 1_000_000L
                : -1L;
            long startNs = System.nanoTime();

            while (true) {
                if (options.getCounter() > 0 && iterations >= options.getCounter()) {
                    break;
                }
                if (deadlineNs > 0 && iterations > 0 && System.nanoTime() >= deadlineNs) {
                    break;
                }

                sendIgnoringPortUnreachable(socket, new DatagramPacket(headerFile, headerFile.length));
                sendIgnoringPortUnreachable(socket, new DatagramPacket(headerLength, headerLength.length));

                for (int offset = 0; offset < data.length; offset += CHUNK_SIZE) {
                    int length = Math.min(CHUNK_SIZE, data.length - offset);
                    
                    // Per-packet pacing: account for actual send time
                    long sendStart = options.getBitrateBps() > 0 ? System.nanoTime() : 0;
                    
                    sendIgnoringPortUnreachable(socket, new DatagramPacket(data, offset, length));
                    metrics.bytesSent += length;
                    
                    // Calculate delay based on target bitrate, subtracting actual send time
                    if (options.getBitrateBps() > 0) {
                        long sendTimeNs = System.nanoTime() - sendStart;
                        double chunkBits = length * 8.0;
                        double targetDelaySeconds = chunkBits / options.getBitrateBps();
                        long targetDelayNs = (long)(targetDelaySeconds * 1_000_000_000.0);
                        
                        if (targetDelayNs > sendTimeNs) {
                            long actualDelayNs = targetDelayNs - sendTimeNs;

                            // For delays >= 1ms, leverage Thread.sleep (allows >1ms precision via nanos param)
                            if (actualDelayNs >= 1_000_000L) {
                                long sleepMs = actualDelayNs / 1_000_000L;
                                int sleepNs = (int)(actualDelayNs % 1_000_000L);
                                try {
                                    Thread.sleep(sleepMs, sleepNs);
                                } catch (InterruptedException ex) {
                                    Thread.currentThread().interrupt();
                                    break;
                                }
                            } else if (actualDelayNs > 0) {
                                // For sub-millisecond delays, busy-wait for high precision
                                long deadline = System.nanoTime() + actualDelayNs;
                                while (System.nanoTime() < deadline) {
                                    Thread.onSpinWait();
                                }
                            }
                        }
                    }
                }

                iterations++;

                if (options.getCounter() == 0 && deadlineNs < 0) {
                    try {
                        Thread.sleep(10);
                    } catch (InterruptedException ex) {
                        Thread.currentThread().interrupt();
                        break;
                    }
                }

                if (deadlineNs > 0 && System.nanoTime() >= deadlineNs) {
                    break;
                }
            }

            metrics.filesProcessed = iterations;
            metrics.elapsedMs = (System.nanoTime() - startNs) / 1_000_000L;
        }
    }

    private static void sendIgnoringPortUnreachable(DatagramSocket socket, DatagramPacket packet) throws IOException {
        try {
            socket.send(packet);
        } catch (PortUnreachableException ex) {
            // Treat lack of local receiver as a benign condition during smoke benchmarks.
        }
    }

    private static void runRecv(CliOptions options, Metrics metrics) throws IOException {
        if (options.getAddress() == null) {
            throw new IllegalStateException("--address is required for --recv");
        }

        Path basePath = options.getFile() != null ? Path.of(options.getFile()) : Path.of("capture.dat");
        Long expectedFiles = options.getCounter() > 0 ? options.getCounter() : null;

        try (MulticastSocket socket = createReceiveSocket(options.getAddress())) {
            byte[] buffer = new byte[65535];
            ReceiveState state = ReceiveState.WAIT_FILE;
            Path targetPath = null;
            long expectedSize = 0L;
            long receivedForFile = 0L;
            OutputStream currentFile = null;
            long filesCaptured = 0L;
            long totalElapsedMs = 0L;
            long deadlineNs = options.getDurationMs() > 0
                ? System.nanoTime() + options.getDurationMs() * 1_000_000L
                : -1L;
            long payloadStartNs = 0L;

            try {
                while (true) {
                    if (expectedFiles != null && filesCaptured >= expectedFiles) {
                        break;
                    }
                    if (deadlineNs > 0 && System.nanoTime() >= deadlineNs) {
                        break;
                    }

                    DatagramPacket packet = new DatagramPacket(buffer, buffer.length);
                    try {
                        socket.receive(packet);
                    } catch (SocketTimeoutException ex) {
                        continue;
                    }

                    int length = packet.getLength();
                    switch (state) {
                        case WAIT_FILE -> {
                            String text = new String(packet.getData(), packet.getOffset(), length, StandardCharsets.UTF_8);
                            if (text.startsWith("FILE:")) {
                                // Always use the basePath specified by --file, ignoring the filename from the sender
                                targetPath = buildCapturePath(basePath, filesCaptured + 1, expectedFiles);
                                state = ReceiveState.WAIT_LENGTH;
                            }
                        }
                        case WAIT_LENGTH -> {
                            String text = new String(packet.getData(), packet.getOffset(), length, StandardCharsets.UTF_8);
                            if (text.startsWith("LENGTH:")) {
                                String value = text.substring(7).trim();
                                try {
                                    expectedSize = Long.parseLong(value);
                                } catch (NumberFormatException ex) {
                                    expectedSize = 0L;
                                }

                                Path resolved = targetPath != null
                                    ? targetPath
                                    : buildCapturePath(basePath, filesCaptured + 1, expectedFiles);
                                targetPath = resolved;

                                Path parent = resolved.getParent();
                                if (parent != null) {
                                    Files.createDirectories(parent);
                                }

                                currentFile = new FileOutputStream(resolved.toFile());
                                receivedForFile = 0L;
                                payloadStartNs = System.nanoTime();

                                if (expectedSize == 0L) {
                                    currentFile.close();
                                    currentFile = null;
                                    filesCaptured++;
                                    targetPath = null;
                                    state = ReceiveState.WAIT_FILE;
                                } else {
                                    state = ReceiveState.RECEIVING;
                                }
                            }
                        }
                        case RECEIVING -> {
                            if (currentFile != null && length > 0) {
                                currentFile.write(packet.getData(), packet.getOffset(), length);
                            }
                            metrics.bytesReceived += length;
                            receivedForFile += length;
                            if (expectedSize > 0 && receivedForFile >= expectedSize) {
                                long payloadEndNs = System.nanoTime();
                                totalElapsedMs += (payloadEndNs - payloadStartNs) / 1_000_000L;
                                if (currentFile != null) {
                                    currentFile.close();
                                    currentFile = null;
                                }
                                filesCaptured++;
                                targetPath = null;
                                expectedSize = 0L;
                                receivedForFile = 0L;
                                state = ReceiveState.WAIT_FILE;
                            }
                        }
                    }
                }
            } finally {
                if (currentFile != null) {
                    currentFile.close();
                }
            }

            metrics.filesProcessed = filesCaptured;
            metrics.elapsedMs = totalElapsedMs;
        }
    }

    private static void runRoute(CliOptions options, Metrics metrics) throws IOException {
        if (options.getInputAddress() == null || options.getOutputAddress() == null) {
            throw new IllegalStateException("--input-address and --output-address are required for --route");
        }

        HostPort output = splitHostPort(options.getOutputAddress());
        InetAddress outHost = InetAddress.getByName(output.host());
        InetSocketAddress destination = new InetSocketAddress(outHost, output.port());

        try (MulticastSocket receiveSocket = createReceiveSocket(options.getInputAddress());
             DatagramSocket sendSocket = new DatagramSocket()) {
            sendSocket.connect(destination);

            byte[] buffer = new byte[65535];
            long deadlineNs = options.getDurationMs() > 0
                ? System.nanoTime() + options.getDurationMs() * 1_000_000L
                : -1L;
            long startNs = System.nanoTime();

            while (true) {
                if (deadlineNs > 0 && System.nanoTime() >= deadlineNs) {
                    break;
                }

                DatagramPacket packet = new DatagramPacket(buffer, buffer.length);
                try {
                    receiveSocket.receive(packet);
                } catch (SocketTimeoutException ex) {
                    continue;
                }

                int length = packet.getLength();
                DatagramPacket forward = new DatagramPacket(packet.getData(), packet.getOffset(), length);
                sendIgnoringPortUnreachable(sendSocket, forward);
                metrics.bytesForwarded += length;
                metrics.packetsForwarded += 1;
            }

            metrics.elapsedMs = (System.nanoTime() - startNs) / 1_000_000L;
        }
    }

    private static MulticastSocket createReceiveSocket(String address) throws IOException {
        HostPort hostPort = splitHostPort(address);
        InetAddress host = InetAddress.getByName(hostPort.host());

        MulticastSocket socket = new MulticastSocket(null);
        socket.setReuseAddress(true);
        socket.setReceiveBufferSize(8*1024*1024);  // 8MB receive buffer

        InetAddress bindAddress;
        if (host.isAnyLocalAddress() || host.isMulticastAddress()) {
            bindAddress = InetAddress.getByName("0.0.0.0");
        } else {
            bindAddress = host;
        }

        socket.bind(new InetSocketAddress(bindAddress, hostPort.port()));
        socket.setSoTimeout(SOCKET_TIMEOUT_MS);

        if (host.isMulticastAddress()) {
            NetworkInterface networkInterface;
            try {
                networkInterface = NetworkInterface.getByInetAddress(bindAddress);
            } catch (SocketException ex) {
                throw new IOException("failed to resolve network interface", ex);
            }
            if (networkInterface == null) {
                try {
                    var interfaces = NetworkInterface.getNetworkInterfaces();
                    while (interfaces != null && interfaces.hasMoreElements()) {
                        var candidate = interfaces.nextElement();
                        if (candidate.supportsMulticast() && candidate.isUp()) {
                            networkInterface = candidate;
                            break;
                        }
                    }
                } catch (SocketException ex) {
                    throw new IOException("failed to enumerate network interfaces", ex);
                }
            }

            if (networkInterface == null) {
                throw new IOException("no multicast-capable network interface available");
            }

            socket.joinGroup(new InetSocketAddress(host, hostPort.port()), networkInterface);
        }

        return socket;
    }

    private static HostPort splitHostPort(String address) {
        int idx = address.lastIndexOf(':');
        if (idx <= 0 || idx == address.length() - 1) {
            throw new IllegalArgumentException("address must be provided as IP:PORT");
        }
        String host = address.substring(0, idx);
        int port;
        try {
            port = Integer.parseInt(address.substring(idx + 1));
        } catch (NumberFormatException ex) {
            throw new IllegalArgumentException("port must be between 1 and 65535");
        }
        if (port <= 0 || port > 65535) {
            throw new IllegalArgumentException("port must be between 1 and 65535");
        }
        return new HostPort(host, port);
    }

    private static Path buildCapturePath(Path base, long index, Long total) {
        if (total != null && total > 1) {
            String name = base.getFileName() != null ? base.getFileName().toString() : "capture.dat";
            String suffixed = name + "." + index;
            Path parent = base.getParent();
            return parent != null ? parent.resolve(suffixed) : Paths.get(suffixed);
        }
        return base;
    }

    private static void printUsage() {
        System.out.println("Usage: udptool [--version] [--help] (--send|--recv|--route) [OPTIONS]\n");
        System.out.println("Common options:");
        System.out.println("  --file PATH                Required for --send/--recv.");
        System.out.println("  --address IP:PORT          Required for --send/--recv.");
        System.out.println("  --input-address IP:PORT    Required for --route.");
        System.out.println("  --output-address IP:PORT   Required for --route.");
        System.out.println("  --counter N                Optional repetition count (0 = infinite). Default: 1.");
        System.out.println("  --durationms MS            Optional duration in milliseconds (0 = no limit). Default: 0.\n");
        System.out.println("  --bitrate BPS              Optional for --send: target bitrate in bits per second (pacing).\n");
        System.out.println("Exit codes:");
        System.out.println("  0 Success");
        System.out.println("  1 Validation error");
        System.out.println("  2 Runtime error");
    }

    private enum ReceiveState {
        WAIT_FILE,
        WAIT_LENGTH,
        RECEIVING
    }

    private static final class Metrics {
        long filesProcessed;
        long bytesSent;
        long bytesReceived;
        long bytesForwarded;
        long packetsForwarded;
        long elapsedMs;
    }

    private record HostPort(String host, int port) {
    }

}
final class CliParser {
    private CliParser() {
    }


    static CliOptions parse(String[] args) {
        CliOptions options = new CliOptions();

        for (int i = 0; i < args.length; i++) {
            String arg = args[i];
            switch (arg) {
                case "--send" -> options.setMode("send");
                case "--recv" -> options.setMode("recv");
                case "--route" -> options.setMode("route");
                case "--file" -> options.setFile(requireValue(args, ++i, "--file"));
                case "--address" -> options.setAddress(requireValue(args, ++i, "--address"));
                case "--input-address" -> options.setInputAddress(requireValue(args, ++i, "--input-address"));
                case "--output-address" -> options.setOutputAddress(requireValue(args, ++i, "--output-address"));
                case "--counter" -> options.setCounter(parseNonNegative(requireValue(args, ++i, "--counter"), "--counter"));
                case "--durationms" -> options.setDurationMs(parseNonNegative(requireValue(args, ++i, "--durationms"), "--durationms"));
                case "--bitrate" -> options.setBitrateBps(parseNonNegative(requireValue(args, ++i, "--bitrate"), "--bitrate"));
                case "--help", "--version" -> { /* handled earlier */ }
                default -> throw new IllegalArgumentException("unknown argument '" + arg + "'");
            }
        }

        return options;
    }

    private static String requireValue(String[] args, int index, String flag) {
        if (index >= args.length) {
            throw new IllegalArgumentException(flag + " requires a value");
        }
        return args[index];
    }

    private static long parseNonNegative(String value, String flag) {
        try {
            long parsed = Long.parseLong(value);
            if (parsed < 0) {
                throw new NumberFormatException();
            }
            return parsed;
        } catch (NumberFormatException ex) {
            throw new IllegalArgumentException(flag + " must be a non-negative integer");
        }
    }
}

final class CliOptions {
    private String mode = "";
    private String file;
    private String address;
    private String inputAddress;
    private String outputAddress;
    private long counter = 1;
    private long durationMs = 0;
    private long bitrateBps = 0; // target send bitrate (bits per second), 0 = unlimited
    private String validationError = "";

    void setMode(String candidate) {
        if (!mode.isEmpty() && !mode.equals(candidate)) {
            throw new IllegalArgumentException("only one of --send, --recv, or --route may be used");
        }
        mode = candidate;
    }

    void setFile(String value) {
        file = value;
    }

    void setAddress(String value) {
        address = value;
    }

    void setInputAddress(String value) {
        inputAddress = value;
    }

    void setOutputAddress(String value) {
        outputAddress = value;
    }

    void setCounter(long value) {
        counter = value;
    }

    void setDurationMs(long value) {
        durationMs = value;
    }

    void setBitrateBps(long value) {
        bitrateBps = value;
    }

    boolean isValid() {
        if (mode.isEmpty()) {
            validationError = "one of --send, --recv, or --route must be specified";
            return false;
        }

        if ("send".equals(mode) || "recv".equals(mode)) {
            if (file == null || file.isEmpty()) {
                validationError = "--file is required for --send/--recv";
                return false;
            }
            if (!isValidAddress(address)) {
                validationError = "--address must be provided as IP:PORT";
                return false;
            }
        }

        if ("route".equals(mode)) {
            if (!isValidAddress(inputAddress) || !isValidAddress(outputAddress)) {
                validationError = "--input-address and --output-address must be provided as IP:PORT";
                return false;
            }
            if (inputAddress.equals(outputAddress)) {
                validationError = "--input-address and --output-address must differ";
                return false;
            }
        }

        validationError = "";
        return true;
    }

    private boolean isValidAddress(String value) {
        if (value == null || value.isBlank()) {
            return false;
        }
        int idx = value.lastIndexOf(':');
        return idx > 0 && idx < value.length() - 1;
    }

    String getValidationError() {
        return validationError;
    }

    String getMode() {
        return mode;
    }

    String getFile() {
        return file;
    }

    String getAddress() {
        return address;
    }

    String getInputAddress() {
        return inputAddress;
    }

    String getOutputAddress() {
        return outputAddress;
    }

    long getCounter() {
        return counter;
    }

    long getDurationMs() {
        return durationMs;
    }

    long getBitrateBps() {
        return bitrateBps;
    }
}

final class JsonEncoder {
    private JsonEncoder() {
    }

    static String encode(Map<String, Object> payload) {
        StringBuilder builder = new StringBuilder();
        builder.append('{');
        boolean first = true;
        for (var entry : payload.entrySet()) {
            if (!first) {
                builder.append(',');
            }
            first = false;
            builder.append('"').append(escape(entry.getKey())).append('"').append(':');
            Object value = entry.getValue();
            if (value == null) {
                builder.append("null");
            } else if (value instanceof Number || value instanceof Boolean) {
                builder.append(value);
            } else {
                builder.append('"').append(escape(value.toString())).append('"');
            }
        }
        builder.append('}');
        return builder.toString();
    }

    private static String escape(String input) {
        return input
            .replace("\\", "\\\\")
            .replace("\"", "\\\"")
            .replace("\n", "\\n")
            .replace("\r", "\\r");
    }
}
