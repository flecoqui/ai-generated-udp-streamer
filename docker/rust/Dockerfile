# syntax=docker/dockerfile:1.6
FROM debian:bookworm-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates \
    && rm -rf /var/lib/apt/lists/*
COPY --chmod=755 bin/udptoolrust /usr/local/bin/udptool
ENTRYPOINT ["/usr/local/bin/udptool"]
