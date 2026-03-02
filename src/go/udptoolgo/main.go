package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
)

const (
	version       = "0.1.0"
	chunkSize     = 4096
	socketTimeout = 200 * time.Millisecond
)

type metrics struct {
	FilesProcessed   int64
	BytesSent        int64
	BytesReceived    int64
	BytesForwarded   int64
	PacketsForwarded int64
	ElapsedMs        int64
}

type mode string

const (
	modeNone  mode = ""
	modeSend  mode = "send"
	modeRecv  mode = "recv"
	modeRoute mode = "route"
)

type options struct {
	Mode          mode   `json:"mode"`
	File          string `json:"file,omitempty"`
	Address       string `json:"address,omitempty"`
	InputAddress  string `json:"input_address,omitempty"`
	OutputAddress string `json:"output_address,omitempty"`
	Counter       int64  `json:"counter"`
	DurationMs    int64  `json:"duration_ms"`
	BitrateBps    int64  `json:"bitrate_bps,omitempty"`
}

func usage() {
	fmt.Print("Usage: udptool [--version] [--help] (--send|--recv|--route) [OPTIONS]\n\n")
	fmt.Println("Common options:")
	fmt.Println("  --file PATH                Required for --send/--recv.")
	fmt.Println("  --address IP:PORT          Required for --send/--recv.")
	fmt.Println("  --input-address IP:PORT    Required for --route.")
	fmt.Println("  --output-address IP:PORT   Required for --route.")
	fmt.Println("  --counter N                Optional repetition count (0 = infinite). Default: 1.")
	fmt.Println("  --durationms MS            Optional duration in milliseconds (0 = no limit). Default: 0.")
	fmt.Println("  --bitrate BPS              Optional send bitrate limit in bits per second (0 = unlimited). Applies to --send only.")
	fmt.Println("Exit codes:")
	fmt.Println("  0 Success")
	fmt.Println("  1 Validation error")
	fmt.Println("  2 Runtime error")
}

func validateAddress(value string) bool {
	if value == "" {
		return false
	}
	idx := strings.LastIndex(value, ":")
	if idx <= 0 || idx == len(value)-1 {
		return false
	}
	return true
}

func parseArgs() (*options, error) {
	opts := &options{Counter: 1, DurationMs: 0}

	var send, recv, route bool
	fs := flag.NewFlagSet("udptool", flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	fs.Usage = usage

	fs.BoolVar(&send, "send", false, "Stream a file over UDP")
	fs.BoolVar(&recv, "recv", false, "Receive a UDP stream")
	fs.BoolVar(&route, "route", false, "Route a UDP stream")
	fs.StringVar(&opts.File, "file", "", "File path")
	fs.StringVar(&opts.Address, "address", "", "Address")
	fs.StringVar(&opts.InputAddress, "input-address", "", "Input address")
	fs.StringVar(&opts.OutputAddress, "output-address", "", "Output address")
	fs.Int64Var(&opts.Counter, "counter", 1, "Repeat count")
	fs.Int64Var(&opts.DurationMs, "durationms", 0, "Duration in milliseconds")
	fs.Int64Var(&opts.BitrateBps, "bitrate", 0, "Target send bitrate in bits per second (0 = unlimited)")

	if err := fs.Parse(os.Args[1:]); err != nil {
		return nil, err
	}

	if send {
		opts.Mode = modeSend
	}
	if recv {
		if opts.Mode != modeNone {
			return nil, errors.New("only one of --send, --recv, or --route may be used")
		}
		opts.Mode = modeRecv
	}
	if route {
		if opts.Mode != modeNone {
			return nil, errors.New("only one of --send, --recv, or --route may be used")
		}
		opts.Mode = modeRoute
	}

	if opts.Counter < 0 {
		return nil, errors.New("--counter must be a non-negative integer")
	}
	if opts.DurationMs < 0 {
		return nil, errors.New("--durationms must be a non-negative integer")
	}

	switch opts.Mode {
	case modeSend, modeRecv:
		if opts.File == "" {
			return nil, errors.New("--file is required for --send/--recv")
		}
		if !validateAddress(opts.Address) {
			return nil, errors.New("--address must be provided as IP:PORT")
		}
	case modeRoute:
		if !validateAddress(opts.InputAddress) || !validateAddress(opts.OutputAddress) {
			return nil, errors.New("--input-address and --output-address must be provided as IP:PORT")
		}
		if opts.InputAddress == opts.OutputAddress {
			return nil, errors.New("--input-address and --output-address must differ")
		}
	default:
		return nil, errors.New("one of --send, --recv, or --route must be specified")
	}

	return opts, nil
}

func splitHostPort(address string) (string, int, error) {
	host, portStr, err := net.SplitHostPort(address)
	if err != nil {
		return "", 0, err
	}
	port, err := strconv.Atoi(portStr)
	if err != nil {
		return "", 0, err
	}
	return host, port, nil
}

func isMulticast(ip net.IP) bool {
	if ip == nil {
		return false
	}
	v4 := ip.To4()
	if v4 == nil {
		return false
	}
	return v4[0] >= 224 && v4[0] <= 239
}

func elapsedMillis(start time.Time) int64 {
	return int64(time.Since(start) / time.Millisecond)
}

func buildCapturePath(base string, index int64, total int64) string {
	if total > 1 {
		dir := filepath.Dir(base)
		name := filepath.Base(base)
		return filepath.Join(dir, fmt.Sprintf("%s.%d", name, index))
	}
	return base
}

func openReceiveConn(address string) (*net.UDPConn, error) {
	host, port, err := splitHostPort(address)
	if err != nil {
		return nil, err
	}

	ip := net.ParseIP(host)

	if isMulticast(ip) {
		addr := &net.UDPAddr{IP: ip, Port: port}
		conn, err := net.ListenMulticastUDP("udp4", nil, addr)
		if err != nil {
			return nil, err
		}
		return conn, nil
	}

	var bindIP net.IP
	if ip != nil && !ip.IsUnspecified() {
		bindIP = ip
	}
	addr := &net.UDPAddr{IP: bindIP, Port: port}
	conn, err := net.ListenUDP("udp4", addr)
	if err != nil {
		return nil, err
	}

	// Set 8MB receive buffer
	if err := conn.SetReadBuffer(8 * 1024 * 1024); err != nil {
		conn.Close()
		return nil, err
	}

	return conn, nil
}

func sanitizeHeaderName(name string, fallback string) string {
	trimmed := strings.TrimSpace(name)
	if trimmed == "" {
		return fallback
	}
	if strings.ContainsAny(trimmed, "/\\") {
		return fallback
	}
	return trimmed
}

func runSend(opts *options, m *metrics) error {
	data, err := os.ReadFile(opts.File)
	if err != nil {
		return err
	}

	dest, err := net.ResolveUDPAddr("udp4", opts.Address)
	if err != nil {
		return err
	}

	conn, err := net.DialUDP("udp4", nil, dest)
	if err != nil {
		return err
	}
	defer conn.Close()

	filename := filepath.Base(opts.File)
	headerFile := []byte(fmt.Sprintf("FILE:%s\n", filename))
	headerLength := []byte(fmt.Sprintf("LENGTH:%d\n", len(data)))

	var iterations int64
	start := time.Now()
	var deadline time.Time
	if opts.DurationMs > 0 {
		deadline = start.Add(time.Duration(opts.DurationMs) * time.Millisecond)
	}

	for {
		if opts.Counter > 0 && iterations >= opts.Counter {
			break
		}
		if !deadline.IsZero() && iterations > 0 && time.Now().After(deadline) {
			break
		}

		if err := writeIgnoringRefused(conn, headerFile); err != nil {
			return err
		}
		if err := writeIgnoringRefused(conn, headerLength); err != nil {
			return err
		}

		for offset := 0; offset < len(data); offset += chunkSize {
			end := offset + chunkSize
			if end > len(data) {
				end = len(data)
			}
			chunk := data[offset:end]

			// Per-packet pacing: account for actual send time
			var sendStart time.Time
			if opts.BitrateBps > 0 {
				sendStart = time.Now()
			}

			written, err := writeCountingIgnoringRefused(conn, chunk)
			if err != nil {
				return err
			}
			m.BytesSent += int64(written)

			// Calculate delay based on target bitrate, subtracting actual send time
			if opts.BitrateBps > 0 {
				sendTime := time.Since(sendStart)
				chunkBits := float64(written) * 8.0
				targetDelaySeconds := chunkBits / float64(opts.BitrateBps)
				targetDelay := time.Duration(targetDelaySeconds * 1e9)

				if targetDelay > sendTime {
					actualDelay := targetDelay - sendTime

					// For delays >= 1ms, use time.Sleep to avoid burning CPU
					if actualDelay >= time.Millisecond {
						time.Sleep(actualDelay)
					} else if actualDelay > 0 {
						// For sub-millisecond delays, use busy-wait for precise timing
						deadline := time.Now().Add(actualDelay)
						for time.Now().Before(deadline) {
							// Busy-wait (spin) for precise timing
						}
					}
				}
			}
		}

		iterations++

		if opts.Counter == 0 && deadline.IsZero() {
			time.Sleep(10 * time.Millisecond)
		}
		if !deadline.IsZero() && time.Now().After(deadline) {
			break
		}
	}

	m.FilesProcessed = iterations
	m.ElapsedMs = elapsedMillis(start)
	return nil
}

func writeIgnoringRefused(conn *net.UDPConn, data []byte) error {
	if _, err := conn.Write(data); err != nil {
		if isConnRefused(err) {
			return nil
		}
		return err
	}
	return nil
}

func writeCountingIgnoringRefused(conn *net.UDPConn, data []byte) (int, error) {
	n, err := conn.Write(data)
	if err != nil {
		if isConnRefused(err) {
			return len(data), nil
		}
		return 0, err
	}
	return n, nil
}

func isConnRefused(err error) bool {
	var opErr *net.OpError
	if errors.As(err, &opErr) {
		if errors.Is(opErr.Err, syscall.ECONNREFUSED) {
			return true
		}
	}
	return errors.Is(err, syscall.ECONNREFUSED)
}

func runRecv(opts *options, m *metrics) error {
	conn, err := openReceiveConn(opts.Address)
	if err != nil {
		return err
	}
	defer conn.Close()

	basePath := opts.File
	if basePath == "" {
		basePath = "capture.dat"
	}

	expectedFiles := opts.Counter
	if expectedFiles < 0 {
		expectedFiles = 0
	}

	type recvState int
	const (
		waitFile recvState = iota
		waitLength
		receiving
	)

	state := waitFile
	var targetPath string
	var expectedSize int64
	var receivedForFile int64
	var currentFile *os.File
	var currentWriter *bufio.Writer
	filesCaptured := int64(0)
	var totalElapsedMs int64
	var payloadStart time.Time

	buf := make([]byte, 65535)
	start := time.Now()
	var deadline time.Time
	if opts.DurationMs > 0 {
		deadline = start.Add(time.Duration(opts.DurationMs) * time.Millisecond)
	}

	for {
		if expectedFiles > 0 && filesCaptured >= expectedFiles {
			break
		}
		if !deadline.IsZero() && time.Now().After(deadline) {
			break
		}

		if err := conn.SetReadDeadline(time.Now().Add(socketTimeout)); err != nil {
			return err
		}

		n, _, err := conn.ReadFromUDP(buf)
		if err != nil {
			if ne, ok := err.(net.Error); ok && ne.Timeout() {
				continue
			}
			if currentFile != nil {
				currentFile.Close()
			}
			return err
		}

		data := buf[:n]

		switch state {
		case waitFile:
			if bytes.HasPrefix(data, []byte("FILE:")) {
				// Always use the basePath specified by --file, ignoring the filename from the sender
				total := int64(0)
				if expectedFiles > 0 {
					total = expectedFiles
				}
				targetPath = buildCapturePath(basePath, filesCaptured+1, total)
				state = waitLength
			}
		case waitLength:
			if bytes.HasPrefix(data, []byte("LENGTH:")) {
				trimmed := strings.TrimSpace(string(data[7:]))
				lengthValue, parseErr := strconv.ParseInt(trimmed, 10, 64)
				if parseErr != nil {
					lengthValue = 0
				}
				expectedSize = lengthValue
				if targetPath == "" {
					total := int64(0)
					if expectedFiles > 0 {
						total = expectedFiles
					}
					targetPath = buildCapturePath(basePath, filesCaptured+1, total)
				}
				if err := os.MkdirAll(filepath.Dir(targetPath), 0o755); err != nil {
					return err
				}
				currentFile, err = os.Create(targetPath)
				if err != nil {
					return err
				}
				currentWriter = bufio.NewWriterSize(currentFile, 256*1024) // 256KB buffer
				receivedForFile = 0
				payloadStart = time.Now()
				state = receiving
				if expectedSize == 0 {
					if currentWriter != nil {
						currentWriter.Flush()
					}
					currentFile.Close()
					currentFile = nil
					currentWriter = nil
					filesCaptured++
					state = waitFile
					targetPath = ""
				}
			}
		case receiving:
			if currentWriter != nil {
				if _, err := currentWriter.Write(data); err != nil {
					currentWriter.Flush()
					currentFile.Close()
					return err
				}
			}
			receivedForFile += int64(len(data))
			m.BytesReceived += int64(len(data))
			if expectedSize > 0 && receivedForFile >= expectedSize {
				payloadEnd := time.Now()
				totalElapsedMs += payloadEnd.Sub(payloadStart).Milliseconds()
				if currentWriter != nil {
					currentWriter.Flush()
				}
				if currentFile != nil {
					currentFile.Close()
					currentFile = nil
					currentWriter = nil
				}
				filesCaptured++
				state = waitFile
				targetPath = ""
				expectedSize = 0
				receivedForFile = 0
			}
		}
	}

	if currentWriter != nil {
		currentWriter.Flush()
	}
	if currentFile != nil {
		currentFile.Close()
	}

	m.FilesProcessed = filesCaptured
	m.ElapsedMs = totalElapsedMs
	return nil
}

func runRoute(opts *options, m *metrics) error {
	recvConn, err := openReceiveConn(opts.InputAddress)
	if err != nil {
		return err
	}
	defer recvConn.Close()

	dest, err := net.ResolveUDPAddr("udp4", opts.OutputAddress)
	if err != nil {
		return err
	}

	sendConn, err := net.DialUDP("udp4", nil, dest)
	if err != nil {
		return err
	}
	defer sendConn.Close()

	buf := make([]byte, 65535)
	start := time.Now()
	var deadline time.Time
	if opts.DurationMs > 0 {
		deadline = start.Add(time.Duration(opts.DurationMs) * time.Millisecond)
	}

	for {
		if !deadline.IsZero() && time.Now().After(deadline) {
			break
		}

		if err := recvConn.SetReadDeadline(time.Now().Add(socketTimeout)); err != nil {
			return err
		}

		n, _, err := recvConn.ReadFromUDP(buf)
		if err != nil {
			if ne, ok := err.(net.Error); ok && ne.Timeout() {
				continue
			}
			return err
		}

		if _, err := sendConn.Write(buf[:n]); err != nil {
			return err
		}

		m.BytesForwarded += int64(n)
		m.PacketsForwarded++
	}

	m.ElapsedMs = elapsedMillis(start)
	return nil
}

func main() {
	if len(os.Args) == 1 {
		usage()
		os.Exit(1)
	}

	for _, arg := range os.Args[1:] {
		if arg == "--help" {
			usage()
			return
		}
		if arg == "--version" {
			fmt.Printf("udptool %s (Go implementation)\n", version)
			return
		}
	}

	opts, err := parseArgs()
	if err != nil {
		fmt.Fprintln(os.Stderr, "Error:", err)
		os.Exit(1)
	}

	var m metrics
	switch opts.Mode {
	case modeSend:
		if err := runSend(opts, &m); err != nil {
			fmt.Fprintln(os.Stderr, "Error:", err)
			os.Exit(2)
		}
	case modeRecv:
		if err := runRecv(opts, &m); err != nil {
			fmt.Fprintln(os.Stderr, "Error:", err)
			os.Exit(2)
		}
	case modeRoute:
		if err := runRoute(opts, &m); err != nil {
			fmt.Fprintln(os.Stderr, "Error:", err)
			os.Exit(2)
		}
	default:
		fmt.Fprintln(os.Stderr, "Error: unsupported mode")
		os.Exit(2)
	}

	payload := map[string]any{
		"event":          "udptool_stub",
		"language":       "go",
		"mode":           string(opts.Mode),
		"file":           opts.File,
		"address":        opts.Address,
		"input_address":  opts.InputAddress,
		"output_address": opts.OutputAddress,
		"counter":        opts.Counter,
		"duration_ms":    opts.DurationMs,
		"bitrate_bps": func() any {
			if opts.Mode == modeSend && opts.BitrateBps > 0 {
				return opts.BitrateBps
			}
			return nil
		}(),
		"files_processed":   m.FilesProcessed,
		"bytes_sent":        m.BytesSent,
		"bytes_received":    m.BytesReceived,
		"bytes_forwarded":   m.BytesForwarded,
		"packets_forwarded": m.PacketsForwarded,
		"elapsed_ms":        m.ElapsedMs,
		"recv_bitrate_bps": func() any {
			if opts.Mode == modeRecv && m.BytesReceived > 0 && m.ElapsedMs > 0 {
				elapsedSeconds := float64(m.ElapsedMs) / 1000.0
				return int64(float64(m.BytesReceived) * 8.0 / elapsedSeconds)
			}
			return nil
		}(),
	}

	enc := json.NewEncoder(os.Stdout)
	if err := enc.Encode(payload); err != nil {
		fmt.Fprintln(os.Stderr, "Error: failed to encode payload:", err)
		os.Exit(2)
	}
}
