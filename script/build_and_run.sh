#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:-run}"
app="$PWD/dist/Usage Depth.app"
case "$mode" in
  run|--verify|--debug|--logs|--telemetry) ;;
  *) echo "Usage: $0 [--verify|--debug|--logs|--telemetry]" >&2; exit 2 ;;
esac
./build.sh "$app"
pkill -x "Usage Depth" 2>/dev/null || true
if [[ "$mode" == "--debug" ]]; then
  exec lldb -- "$app/Contents/MacOS/Usage Depth"
fi
/usr/bin/open -n "$app"
case "$mode" in
  --verify) sleep 2; pgrep -x "Usage Depth" ;;
  --logs) /usr/bin/log stream --info --predicate 'process == "Usage Depth"' ;;
  --telemetry) /usr/bin/log stream --info --predicate 'subsystem == "com.anrilombard.UsageDepth"' ;;
esac
