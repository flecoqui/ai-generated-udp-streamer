# syntax=docker/dockerfile:1.6
FROM golang:1.22-bookworm AS build
WORKDIR /src
COPY src/go/udptoolgo/go.mod /src/
COPY src/go/udptoolgo/main.go /src/
RUN mkdir -p /out && go build -o /out/udptool ./...

FROM debian:bookworm-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build /out/udptool /usr/local/bin/udptool
ENTRYPOINT ["/usr/local/bin/udptool"]
