# syntax=docker/dockerfile:1.6
FROM debian:bookworm-slim

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates bash tar \
    && rm -rf /var/lib/apt/lists/*

COPY bin/udptooljava /usr/local/bin/udptool
RUN chmod +x /usr/local/bin/udptool

ENTRYPOINT ["/usr/local/bin/udptool"]
