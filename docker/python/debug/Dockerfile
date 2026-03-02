# syntax=docker/dockerfile:1.6
FROM python:3.12-slim
COPY src/python/udptoolpython/main.py /usr/local/bin/udptool
RUN sed -i 's/\r$//' /usr/local/bin/udptool && chmod +x /usr/local/bin/udptool
ENTRYPOINT ["/usr/local/bin/udptool"]
