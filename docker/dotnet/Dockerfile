# syntax=docker/dockerfile:1.6
FROM mcr.microsoft.com/dotnet/runtime-deps:8.0
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates \
    && rm -rf /var/lib/apt/lists/*
COPY --chmod=755 bin/udptooldotnet /usr/local/bin/udptool
ENTRYPOINT ["/usr/local/bin/udptool"]
