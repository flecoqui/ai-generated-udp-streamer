# syntax=docker/dockerfile:1.6
FROM mcr.microsoft.com/dotnet/sdk:8.0 AS build
WORKDIR /src
COPY src/dotnet/udptooldotnet/ /src/
RUN dotnet publish udptooldotnet.csproj \
    -c Release \
    -r linux-x64 \
    -p:PublishSingleFile=true \
    --self-contained true \
    -o /out

FROM mcr.microsoft.com/dotnet/runtime-deps:8.0
COPY --from=build /out/udptooldotnet /usr/local/bin/udptool
ENTRYPOINT ["/usr/local/bin/udptool"]
