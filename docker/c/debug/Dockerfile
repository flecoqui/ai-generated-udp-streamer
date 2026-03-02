# syntax=docker/dockerfile:1.6
FROM gcc:13-bookworm AS build
WORKDIR /src
COPY src/c/udptoolc/ /src/
RUN mkdir -p /out \
    && gcc -std=c17 -O2 -Wall -Wextra main.c -o /out/udptool

FROM debian:bookworm-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build /out/udptool /usr/local/bin/udptool
ENTRYPOINT ["/usr/local/bin/udptool"]
