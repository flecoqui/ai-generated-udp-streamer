#!/usr/bin/env bash
set -euo pipefail
exec java -cp /opt/udptool com.example.udptool.Main "$@"
