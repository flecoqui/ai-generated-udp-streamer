# syntax=docker/dockerfile:1.6
FROM eclipse-temurin:21-jdk AS build
WORKDIR /src
COPY src/java/udptooljava/ /src/
RUN mkdir -p /out \
    && javac -d /out $(find src/main/java -name '*.java')

FROM eclipse-temurin:21-jre
COPY --from=build /out /opt/udptool
COPY docker/java/udptool.sh /usr/local/bin/udptool
RUN chmod +x /usr/local/bin/udptool
ENTRYPOINT ["/usr/local/bin/udptool"]
