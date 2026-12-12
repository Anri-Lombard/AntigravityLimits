#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:-run}"
app="$PWD/dist/AntigravityLimits.app"
case "$mode" in
  run|--verify|--debug|--logs|--telemetry) ;;
  *) echo "Usage: $0 [--verify|--debug|--logs|--telemetry]" >&2; exit 2 ;;
esac
./build.sh "$app"
pkill -x AntigravityLimits 2>/dev/null || true
if [[ "$mode" == "--debug" ]]; then
  exec lldb -- "$app/Contents/MacOS/AntigravityLimits"
fi
/usr/bin/open -n "$app"
case "$mode" in
  --verify) sleep 2; pgrep -x AntigravityLimits ;;
  --logs) /usr/bin/log stream --info --predicate 'process == "AntigravityLimits"' ;;
  --telemetry) /usr/bin/log stream --info --predicate 'subsystem == "com.anrilombard.AntigravityLimits"' ;;
esac
