#define _DEFAULT_SOURCE
#define _POSIX_C_SOURCE 200809L

#include <arpa/inet.h>
#include <errno.h>
#include <limits.h>
#include <netinet/in.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

#define VERSION "0.1.0"
#define CHUNK_SIZE 4096
#define SOCKET_TIMEOUT_MS 200
#define MAX_HOST_LEN 256

typedef struct {
    long files_processed;
    long bytes_sent;
    long bytes_received;
    long bytes_forwarded;
    long packets_forwarded;
    long elapsed_ms;
} run_metrics;

typedef enum {
    MODE_NONE = 0,
    MODE_SEND,
    MODE_RECV,
    MODE_ROUTE
} operation_mode;

typedef struct {
    operation_mode mode;
    const char *file_path;
    const char *address;
    const char *input_address;
    const char *output_address;
    long counter;
    long duration_ms;
    long bitrate_bps; // target transmission bitrate (bits per second), 0 = unlimited
} cli_options;

static void print_usage(void);
static bool validate_address(const char *addr);
static bool parse_long(const char *value, long *out);
static int validate_options(const cli_options *opts);
static uint64_t monotonic_ms(void);
static int split_host_port(const char *address, char *host, size_t host_len, int *port);
static bool is_multicast_address(const char *host);
static int configure_receive_socket(int sockfd, const char *host);
static void build_capture_path(const char *base, long index, long total, char *output, size_t output_len);
static void emit_metrics(const cli_options *opts, const run_metrics *metrics);

static int run_send(const cli_options *opts, run_metrics *metrics);
static int run_recv(const cli_options *opts, run_metrics *metrics);
static int run_route(const cli_options *opts, run_metrics *metrics);

static void print_usage(void) {
    printf("Usage: udptool [--version] [--help] (--send|--recv|--route) [OPTIONS]\n\n");
    printf("Common options:\n");
    printf("  --file PATH                Required for --send/--recv.\n");
    printf("  --address IP:PORT          Required for --send/--recv.\n");
    printf("  --input-address IP:PORT    Required for --route.\n");
    printf("  --output-address IP:PORT   Required for --route.\n");
    printf("  --counter N                Optional repetition count (0 = infinite). Default: 1.\n");
    printf("  --durationms MS            Optional duration in milliseconds (0 = no limit). Default: 0.\n");
    printf("  --bitrate BPS              Optional send bitrate limit in bits per second (0 = unlimited). Applies to --send only.\n\n");
    printf("Exit codes:\n");
    printf("  0 Success\n");
    printf("  1 Validation error\n");
    printf("  2 Runtime error\n");
}

static bool validate_address(const char *addr) {
    if (addr == NULL) {
        return false;
    }
    const char *colon = strrchr(addr, ':');
    if (colon == NULL || colon == addr || *(colon + 1) == '\0') {
        return false;
    }
    return true;
}

static bool parse_long(const char *value, long *out) {
    if (value == NULL || out == NULL) {
        return false;
    }
    errno = 0;
    char *endptr = NULL;
    long parsed = strtol(value, &endptr, 10);
    if (errno != 0 || endptr == value || *endptr != '\0') {
        return false;
    }
    if (parsed < 0) {
        return false;
    }
    *out = parsed;
    return true;
}

static int validate_options(const cli_options *opts) {
    if (opts->mode == MODE_NONE) {
        fprintf(stderr, "Error: one of --send, --recv, or --route must be specified.\n");
        return 1;
    }

    if (opts->mode == MODE_SEND || opts->mode == MODE_RECV) {
        if (opts->file_path == NULL) {
            fprintf(stderr, "Error: --file is required for --send/--recv.\n");
            return 1;
        }
        if (!validate_address(opts->address)) {
            fprintf(stderr, "Error: --address must be provided as IP:PORT.\n");
            return 1;
        }
    }

    if (opts->mode == MODE_ROUTE) {
        if (!validate_address(opts->input_address) || !validate_address(opts->output_address)) {
            fprintf(stderr, "Error: --input-address and --output-address must be provided as IP:PORT.\n");
            return 1;
        }
        if (strcmp(opts->input_address, opts->output_address) == 0) {
            fprintf(stderr, "Error: --input-address and --output-address must differ.\n");
            return 1;
        }
    }

    return 0;
}

static uint64_t monotonic_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)ts.tv_nsec / 1000000ULL;
}

static uint64_t monotonic_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

static int split_host_port(const char *address, char *host, size_t host_len, int *port) {
    const char *colon = strrchr(address, ':');
    if (colon == NULL || colon == address) {
        return -1;
    }
    size_t host_length = (size_t)(colon - address);
    if (host_length >= host_len) {
        host_length = host_len - 1;
    }
    memcpy(host, address, host_length);
    host[host_length] = '\0';

    char *endptr = NULL;
    long parsed = strtol(colon + 1, &endptr, 10);
    if (parsed <= 0 || parsed > 65535 || (endptr != NULL && *endptr != '\0')) {
        return -1;
    }
    *port = (int)parsed;
    return 0;
}

static bool is_multicast_address(const char *host) {
    struct in_addr addr;
    if (inet_aton(host, &addr) == 0) {
        return false;
    }
    unsigned char first_octet = (unsigned char)(ntohl(addr.s_addr) >> 24);
    return first_octet >= 224 && first_octet <= 239;
}

static int configure_receive_socket(int sockfd, const char *host) {
    int reuse = 1;
    if (setsockopt(sockfd, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse)) < 0) {
        return -1;
    }

    int rcvbuf = 4 * 1024 * 1024;  // 4MB receive buffer
    if (setsockopt(sockfd, SOL_SOCKET, SO_RCVBUF, &rcvbuf, sizeof(rcvbuf)) < 0) {
        // Not fatal - kernel will use maximum allowed
        perror("Warning: failed to set SO_RCVBUF");
    }

    struct timeval tv;
    tv.tv_sec = SOCKET_TIMEOUT_MS / 1000;
    tv.tv_usec = (SOCKET_TIMEOUT_MS % 1000) * 1000;
    if (setsockopt(sockfd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv)) < 0) {
        return -1;
    }

    if (host != NULL && is_multicast_address(host)) {
        struct ip_mreq mreq;
        memset(&mreq, 0, sizeof(mreq));
        if (inet_aton(host, &mreq.imr_multiaddr) == 0) {
            return -1;
        }
        mreq.imr_interface.s_addr = htonl(INADDR_ANY);
        if (setsockopt(sockfd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq, sizeof(mreq)) < 0) {
            return -1;
        }
    }

    return 0;
}

static void build_capture_path(const char *base, long index, long total, char *output, size_t output_len) {
    if (index <= 1) {
        snprintf(output, output_len, "%s", base);
    } else if (total > 0) {
        snprintf(output, output_len, "%s.%ld", base, index);
    } else {
        snprintf(output, output_len, "%s.%ld", base, index);
    }
}

static int run_send(const cli_options *opts, run_metrics *metrics) {
    char host[MAX_HOST_LEN];
    int port = 0;
    if (split_host_port(opts->address, host, sizeof(host), &port) != 0) {
        fprintf(stderr, "Error: failed to parse address\n");
        return 2;
    }

    FILE *file = fopen(opts->file_path, "rb");
    if (file == NULL) {
        perror("Error opening file");
        return 2;
    }

    struct stat st;
    if (stat(opts->file_path, &st) != 0) {
        perror("Error stating file");
        fclose(file);
        return 2;
    }

    size_t file_size = (size_t)st.st_size;
    unsigned char *buffer = NULL;
    if (file_size > 0) {
        buffer = (unsigned char *)malloc(file_size);
        if (buffer == NULL) {
            fprintf(stderr, "Error: failed to allocate buffer\n");
            fclose(file);
            return 2;
        }
        size_t read_bytes = fread(buffer, 1, file_size, file);
        if (read_bytes != file_size) {
            fprintf(stderr, "Error: failed to read file\n");
            free(buffer);
            fclose(file);
            return 2;
        }
    }
    fclose(file);

    int sockfd = socket(AF_INET, SOCK_DGRAM, 0);
    if (sockfd < 0) {
        perror("Error creating socket");
        free(buffer);
        return 2;
    }

    // Set large send buffer for better throughput
    int sndbuf = 4 * 1024 * 1024;  // 4MB send buffer
    if (setsockopt(sockfd, SOL_SOCKET, SO_SNDBUF, &sndbuf, sizeof(sndbuf)) < 0) {
        // Not fatal - kernel will use maximum allowed
        perror("Warning: failed to set SO_SNDBUF");
    }

    struct sockaddr_in dest;
    memset(&dest, 0, sizeof(dest));
    dest.sin_family = AF_INET;
    dest.sin_port = htons((uint16_t)port);
    if (inet_aton(host, &dest.sin_addr) == 0) {
        fprintf(stderr, "Error: invalid destination host\n");
        free(buffer);
        close(sockfd);
        return 2;
    }

    long iterations = 0;
    long bytes_sent = 0;
    uint64_t start = monotonic_ms();
    uint64_t deadline = 0;
    if (opts->duration_ms > 0) {
        deadline = start + (uint64_t)opts->duration_ms;
    }

    const char *filename = strrchr(opts->file_path, '/');
    filename = (filename != NULL) ? filename + 1 : opts->file_path;

    while (true) {
        if (opts->counter > 0 && iterations >= opts->counter) {
            break;
        }
        if (deadline > 0 && iterations > 0 && monotonic_ms() >= deadline) {
            break;
        }

        char header_file[512];
        char header_length[512];
        int file_len = snprintf(header_file, sizeof(header_file), "FILE:%s\n", filename);
        int length_len = snprintf(header_length, sizeof(header_length), "LENGTH:%zu\n", file_size);
        if (file_len < 0 || length_len < 0) {
            fprintf(stderr, "Error: failed to create headers\n");
            free(buffer);
            close(sockfd);
            return 2;
        }

        if (sendto(sockfd, header_file, (size_t)file_len, 0, (struct sockaddr *)&dest, sizeof(dest)) < 0) {
            perror("Error sending header");
            free(buffer);
            close(sockfd);
            return 2;
        }
        if (sendto(sockfd, header_length, (size_t)length_len, 0, (struct sockaddr *)&dest, sizeof(dest)) < 0) {
            perror("Error sending length");
            free(buffer);
            close(sockfd);
            return 2;
        }

        for (size_t offset = 0; offset < file_size; offset += CHUNK_SIZE) {
            size_t chunk = file_size - offset;
            if (chunk > CHUNK_SIZE) {
                chunk = CHUNK_SIZE;
            }
            
            // Per-packet pacing: account for actual send time
            uint64_t send_start = 0;
            if (opts->bitrate_bps > 0) {
                send_start = monotonic_ns();
            }
            
            if (sendto(sockfd, buffer + offset, chunk, 0, (struct sockaddr *)&dest, sizeof(dest)) < 0) {
                perror("Error sending payload");
                free(buffer);
                close(sockfd);
                return 2;
            }
            bytes_sent += (long)chunk;
            
            // Calculate delay based on target bitrate, subtracting actual send time
            if (opts->bitrate_bps > 0) {
                uint64_t send_end = monotonic_ns();
                uint64_t send_time_ns = send_end - send_start;
                
                double chunk_bits = (double)chunk * 8.0;
                double target_delay_seconds = chunk_bits / (double)opts->bitrate_bps;
                uint64_t target_delay_ns = (uint64_t)(target_delay_seconds * 1000000000.0);
                
                if (target_delay_ns > send_time_ns) {
                    uint64_t actual_delay_ns = target_delay_ns - send_time_ns;
                    
                    // For delays >= 1ms, use usleep to avoid burning CPU
                    if (actual_delay_ns >= 1000000ULL) {
                        usleep(actual_delay_ns / 1000ULL);
                    }
                    // For sub-millisecond delays, use busy-wait for precise timing
                    else if (actual_delay_ns > 0) {
                        uint64_t deadline = monotonic_ns() + actual_delay_ns;
                        while (monotonic_ns() < deadline) {
                            // Busy-wait (spin) for precise timing
                        }
                    }
                }
            }
        }

        iterations += 1;

        if (opts->counter == 0 && deadline == 0) {
            usleep(10000);
        }
        if (deadline > 0 && monotonic_ms() >= deadline) {
            break;
        }
    }

    free(buffer);
    close(sockfd);

    uint64_t end = monotonic_ms();
    metrics->files_processed = iterations;
    metrics->bytes_sent = bytes_sent;
    metrics->elapsed_ms = (long)(end - start);
    return 0;
}

typedef enum {
    RECV_WAIT_FILE,
    RECV_WAIT_LENGTH,
    RECV_DATA
} recv_state;

static int run_recv(const cli_options *opts, run_metrics *metrics) {
    char host[MAX_HOST_LEN];
    int port = 0;
    if (split_host_port(opts->address, host, sizeof(host), &port) != 0) {
        fprintf(stderr, "Error: failed to parse address\n");
        return 2;
    }

    int sockfd = socket(AF_INET, SOCK_DGRAM, 0);
    if (sockfd < 0) {
        perror("Error creating socket");
        return 2;
    }

    struct sockaddr_in bind_addr;
    memset(&bind_addr, 0, sizeof(bind_addr));
    bind_addr.sin_family = AF_INET;
    bind_addr.sin_port = htons((uint16_t)port);
    if (strcmp(host, "0.0.0.0") == 0 || is_multicast_address(host)) {
        bind_addr.sin_addr.s_addr = htonl(INADDR_ANY);
    } else {
        if (inet_aton(host, &bind_addr.sin_addr) == 0) {
            fprintf(stderr, "Error: invalid bind host\n");
            close(sockfd);
            return 2;
        }
    }

    if (configure_receive_socket(sockfd, host) != 0) {
        perror("Error configuring socket");
        close(sockfd);
        return 2;
    }

    if (bind(sockfd, (struct sockaddr *)&bind_addr, sizeof(bind_addr)) < 0) {
        perror("Error binding socket");
        close(sockfd);
        return 2;
    }

    const char *base_file = opts->file_path;
    if (base_file == NULL) {
        base_file = "capture.dat";
    }

    long expected_files = (opts->counter > 0) ? opts->counter : 0;
    long files_captured = 0;
    long bytes_received = 0;
    long total_elapsed_ms = 0;
    uint64_t start = monotonic_ms();
    uint64_t deadline = 0;
    if (opts->duration_ms > 0) {
        deadline = start + (uint64_t)opts->duration_ms;
    }

    recv_state state = RECV_WAIT_FILE;
    FILE *current_file = NULL;
    long expected_size = 0;
    long received_size = 0;
    uint64_t payload_start = 0;

    char buffer[65535];
    char capture_path[PATH_MAX];

    while (true) {
        if (deadline > 0 && monotonic_ms() >= deadline) {
            break;
        }
        if (expected_files > 0 && files_captured >= expected_files) {
            break;
        }

        ssize_t len = recv(sockfd, buffer, sizeof(buffer), 0);
        if (len < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                continue;
            }
            perror("Error receiving datagram");
            if (current_file != NULL) {
                fclose(current_file);
            }
            close(sockfd);
            return 2;
        }

        if (state == RECV_WAIT_FILE) {
            if (len > 5 && strncmp(buffer, "FILE:", 5) == 0) {
                // Always use the base_file path specified by --file, ignoring the filename from the sender
                build_capture_path(base_file, files_captured + 1, expected_files, capture_path, sizeof(capture_path));
                state = RECV_WAIT_LENGTH;
            }
            continue;
        }

        if (state == RECV_WAIT_LENGTH) {
            if (len > 7 && strncmp(buffer, "LENGTH:", 7) == 0) {
                expected_size = strtol(buffer + 7, NULL, 10);
                current_file = fopen(capture_path, "wb");
                if (current_file == NULL) {
                    perror("Error opening output file");
                    close(sockfd);
                    return 2;
                }
                received_size = 0;
                payload_start = monotonic_ms();
                state = RECV_DATA;
            }
            continue;
        }

        if (state == RECV_DATA) {
            if (current_file != NULL) {
                size_t written = fwrite(buffer, 1, (size_t)len, current_file);
                if ((ssize_t)written != len) {
                    perror("Error writing output file");
                    fclose(current_file);
                    close(sockfd);
                    return 2;
                }
            }
            received_size += (long)len;
            bytes_received += (long)len;
            if (expected_size > 0 && received_size >= expected_size) {
                uint64_t payload_end = monotonic_ms();
                total_elapsed_ms += (long)(payload_end - payload_start);
                if (current_file != NULL) {
                    fclose(current_file);
                    current_file = NULL;
                }
                files_captured += 1;
                state = RECV_WAIT_FILE;
            }
        }
    }

    if (current_file != NULL) {
        fclose(current_file);
    }
    close(sockfd);

    metrics->files_processed = files_captured;
    metrics->bytes_received = bytes_received;
    metrics->elapsed_ms = total_elapsed_ms;
    return 0;
}

static int run_route(const cli_options *opts, run_metrics *metrics) {
    char in_host[MAX_HOST_LEN];
    int in_port = 0;
    if (split_host_port(opts->input_address, in_host, sizeof(in_host), &in_port) != 0) {
        fprintf(stderr, "Error: failed to parse input address\n");
        return 2;
    }

    char out_host[MAX_HOST_LEN];
    int out_port = 0;
    if (split_host_port(opts->output_address, out_host, sizeof(out_host), &out_port) != 0) {
        fprintf(stderr, "Error: failed to parse output address\n");
        return 2;
    }

    int recv_sock = socket(AF_INET, SOCK_DGRAM, 0);
    if (recv_sock < 0) {
        perror("Error creating receive socket");
        return 2;
    }

    struct sockaddr_in bind_addr;
    memset(&bind_addr, 0, sizeof(bind_addr));
    bind_addr.sin_family = AF_INET;
    bind_addr.sin_port = htons((uint16_t)in_port);
    if (strcmp(in_host, "0.0.0.0") == 0 || is_multicast_address(in_host)) {
        bind_addr.sin_addr.s_addr = htonl(INADDR_ANY);
    } else {
        if (inet_aton(in_host, &bind_addr.sin_addr) == 0) {
            fprintf(stderr, "Error: invalid input host\n");
            close(recv_sock);
            return 2;
        }
    }

    if (configure_receive_socket(recv_sock, in_host) != 0) {
        perror("Error configuring receive socket");
        close(recv_sock);
        return 2;
    }

    if (bind(recv_sock, (struct sockaddr *)&bind_addr, sizeof(bind_addr)) < 0) {
        perror("Error binding receive socket");
        close(recv_sock);
        return 2;
    }

    int send_sock = socket(AF_INET, SOCK_DGRAM, 0);
    if (send_sock < 0) {
        perror("Error creating send socket");
        close(recv_sock);
        return 2;
    }

    struct sockaddr_in dest_addr;
    memset(&dest_addr, 0, sizeof(dest_addr));
    dest_addr.sin_family = AF_INET;
    dest_addr.sin_port = htons((uint16_t)out_port);
    if (inet_aton(out_host, &dest_addr.sin_addr) == 0) {
        fprintf(stderr, "Error: invalid output host\n");
        close(recv_sock);
        close(send_sock);
        return 2;
    }

    uint64_t start = monotonic_ms();
    uint64_t deadline = 0;
    if (opts->duration_ms > 0) {
        deadline = start + (uint64_t)opts->duration_ms;
    }

    long bytes_forwarded = 0;
    long packets_forwarded = 0;

    char buffer[65535];
    while (true) {
        if (deadline > 0 && monotonic_ms() >= deadline) {
            break;
        }

        ssize_t len = recv(recv_sock, buffer, sizeof(buffer), 0);
        if (len < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                continue;
            }
            perror("Error receiving datagram");
            close(recv_sock);
            close(send_sock);
            return 2;
        }

        ssize_t sent = sendto(send_sock, buffer, (size_t)len, 0, (struct sockaddr *)&dest_addr, sizeof(dest_addr));
        if (sent < 0) {
            perror("Error forwarding datagram");
            close(recv_sock);
            close(send_sock);
            return 2;
        }

        bytes_forwarded += (long)sent;
        packets_forwarded += 1;
    }

    close(recv_sock);
    close(send_sock);

    uint64_t end = monotonic_ms();
    metrics->bytes_forwarded = bytes_forwarded;
    metrics->packets_forwarded = packets_forwarded;
    metrics->elapsed_ms = (long)(end - start);
    return 0;
}

static void emit_metrics(const cli_options *opts, const run_metrics *metrics) {
    const char *mode = "unknown";
    switch (opts->mode) {
    case MODE_SEND:
        mode = "send";
        break;
    case MODE_RECV:
        mode = "recv";
        break;
    case MODE_ROUTE:
        mode = "route";
        break;
    default:
        break;
    }

    printf("{\"event\":\"udptool_stub\",\"language\":\"c\",\"mode\":\"%s\"", mode);
    if (opts->file_path) {
        printf(",\"file\":\"%s\"", opts->file_path);
    } else {
        printf(",\"file\":null");
    }
    if (opts->address) {
        printf(",\"address\":\"%s\"", opts->address);
    } else {
        printf(",\"address\":null");
    }
    if (opts->input_address) {
        printf(",\"input_address\":\"%s\"", opts->input_address);
    } else {
        printf(",\"input_address\":null");
    }
    if (opts->output_address) {
        printf(",\"output_address\":\"%s\"", opts->output_address);
    } else {
        printf(",\"output_address\":null");
    }
    printf(",\"counter\":%ld,\"duration_ms\":%ld", opts->counter, opts->duration_ms);
    if (opts->bitrate_bps > 0 && opts->mode == MODE_SEND) {
        printf(",\"bitrate_bps\":%ld", opts->bitrate_bps);
    } else {
        printf(",\"bitrate_bps\":null");
    }
    printf(",\"files_processed\":%ld", metrics->files_processed);
    printf(",\"bytes_sent\":%ld", metrics->bytes_sent);
    printf(",\"bytes_received\":%ld", metrics->bytes_received);
    printf(",\"bytes_forwarded\":%ld", metrics->bytes_forwarded);
    printf(",\"packets_forwarded\":%ld", metrics->packets_forwarded);
    printf(",\"elapsed_ms\":%ld", metrics->elapsed_ms);
    
    // Calculate and emit reception bitrate for recv mode
    if (opts->mode == MODE_RECV && metrics->bytes_received > 0 && metrics->elapsed_ms > 0) {
        double elapsed_seconds = (double)metrics->elapsed_ms / 1000.0;
        long recv_bitrate_bps = (long)((double)metrics->bytes_received * 8.0 / elapsed_seconds);
        printf(",\"recv_bitrate_bps\":%ld", recv_bitrate_bps);
    } else {
        printf(",\"recv_bitrate_bps\":null");
    }
    
    printf("}\n");
}

int main(int argc, char **argv) {
    if (argc == 1) {
        print_usage();
        return 1;
    }

    cli_options opts = {0};
    opts.counter = 1;
    opts.duration_ms = 0;

    for (int i = 1; i < argc; ++i) {
        const char *arg = argv[i];
        if (strcmp(arg, "--help") == 0) {
            print_usage();
            return 0;
        } else if (strcmp(arg, "--version") == 0) {
            printf("udptool %s (C implementation)\n", VERSION);
            return 0;
        } else if (strcmp(arg, "--send") == 0) {
            if (opts.mode != MODE_NONE) {
                fprintf(stderr, "Error: only one of --send, --recv, or --route may be used.\n");
                return 1;
            }
            opts.mode = MODE_SEND;
        } else if (strcmp(arg, "--recv") == 0) {
            if (opts.mode != MODE_NONE) {
                fprintf(stderr, "Error: only one of --send, --recv, or --route may be used.\n");
                return 1;
            }
            opts.mode = MODE_RECV;
        } else if (strcmp(arg, "--route") == 0) {
            if (opts.mode != MODE_NONE) {
                fprintf(stderr, "Error: only one of --send, --recv, or --route may be used.\n");
                return 1;
            }
            opts.mode = MODE_ROUTE;
        } else if (strcmp(arg, "--file") == 0) {
            if (i + 1 >= argc) {
                fprintf(stderr, "Error: --file requires a value.\n");
                return 1;
            }
            opts.file_path = argv[++i];
        } else if (strcmp(arg, "--address") == 0) {
            if (i + 1 >= argc) {
                fprintf(stderr, "Error: --address requires a value.\n");
                return 1;
            }
            opts.address = argv[++i];
        } else if (strcmp(arg, "--input-address") == 0) {
            if (i + 1 >= argc) {
                fprintf(stderr, "Error: --input-address requires a value.\n");
                return 1;
            }
            opts.input_address = argv[++i];
        } else if (strcmp(arg, "--output-address") == 0) {
            if (i + 1 >= argc) {
                fprintf(stderr, "Error: --output-address requires a value.\n");
                return 1;
            }
            opts.output_address = argv[++i];
        } else if (strcmp(arg, "--counter") == 0) {
            if (i + 1 >= argc) {
                fprintf(stderr, "Error: --counter requires a value.\n");
                return 1;
            }
            if (!parse_long(argv[++i], &opts.counter)) {
                fprintf(stderr, "Error: --counter must be a non-negative integer.\n");
                return 1;
            }
        } else if (strcmp(arg, "--durationms") == 0) {
            if (i + 1 >= argc) {
                fprintf(stderr, "Error: --durationms requires a value.\n");
                return 1;
            }
            if (!parse_long(argv[++i], &opts.duration_ms)) {
                fprintf(stderr, "Error: --durationms must be a non-negative integer.\n");
                return 1;
            }
        } else if (strcmp(arg, "--bitrate") == 0) {
            if (i + 1 >= argc) {
                fprintf(stderr, "Error: --bitrate requires a value.\n");
                return 1;
            }
            if (!parse_long(argv[++i], &opts.bitrate_bps)) {
                fprintf(stderr, "Error: --bitrate must be a non-negative integer (bits per second).\n");
                return 1;
            }
        } else {
            fprintf(stderr, "Error: unknown argument '%s'.\n", arg);
            return 1;
        }
    }

    int validation = validate_options(&opts);
    if (validation != 0) {
        return validation;
    }

    run_metrics metrics = {0};
    int rc = 0;
    switch (opts.mode) {
    case MODE_SEND:
        rc = run_send(&opts, &metrics);
        break;
    case MODE_RECV:
        rc = run_recv(&opts, &metrics);
        break;
    case MODE_ROUTE:
        rc = run_route(&opts, &metrics);
        break;
    default:
        rc = 1;
        break;
    }

    if (rc != 0) {
        return rc;
    }

    emit_metrics(&opts, &metrics);
    return 0;
}
