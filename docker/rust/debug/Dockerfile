# syntax=docker/dockerfile:1.6
FROM rust:1.76-bookworm AS build
WORKDIR /src
COPY src/rust/udptoolrust/ /src/
RUN rm -f Cargo.lock && cargo build --release

FROM debian:bookworm-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build /src/target/release/udptoolrust /usr/local/bin/udptool
ENTRYPOINT ["/usr/local/bin/udptool"]
