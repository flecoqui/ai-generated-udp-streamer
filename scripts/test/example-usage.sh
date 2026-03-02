#!/usr/bin/env bash
# Example usage of test scripts with LANGUAGES and BITRATE_BPS environment variables

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "=========================================="
echo "Test Script Usage Examples"
echo "=========================================="
echo ""

echo "1. Run all languages with default 1 Mbps bitrate:"
echo "   scripts/test/test-send-recv.sh"
echo ""

echo "2. Test only C language with 2 Mbps bitrate:"
echo "   LANGUAGES=\"c\" BITRATE_BPS=2000000 scripts/test/test-send-recv.sh"
echo ""

echo "3. Test C and Go languages with 5 Mbps bitrate:"
echo "   LANGUAGES=\"c go\" BITRATE_BPS=5000000 scripts/test/test-send-recv.sh"
echo ""

echo "4. Test all languages except Python with 10 Mbps bitrate:"
echo "   LANGUAGES=\"c go rust dotnet java\" BITRATE_BPS=10000000 scripts/test/test-send-recv.sh"
echo ""

echo "5. Performance test for Rust only with 1 Mbps:"
echo "   LANGUAGES=\"rust\" BITRATE_BPS=1000000 scripts/test/test-send-recv-perf.sh"
echo ""

echo "6. Load test (60s) for .NET with 3 Mbps:"
echo "   LANGUAGES=\"dotnet\" BITRATE_BPS=3000000 scripts/test/test-send-recv-load.sh"
echo ""

echo "7. Route test for Java with 1.5 Mbps:"
echo "   LANGUAGES=\"java\" BITRATE_BPS=1500000 scripts/test/test-send-route-recv.sh"
echo ""

echo "8. Docker test for Python with 500 Kbps:"
echo "   LANGUAGES=\"python\" BITRATE_BPS=500000 scripts/test/test-docker-send-recv.sh"
echo ""

echo "=========================================="
echo "Available Languages:"
echo "  c go rust dotnet python java"
echo ""
echo "Default Values:"
echo "  LANGUAGES=\"c go rust dotnet python java\""
echo "  BITRATE_BPS=1000000  (1 Mbps)"
echo "=========================================="
