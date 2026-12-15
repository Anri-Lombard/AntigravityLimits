#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:-run}"
app="$PWD/dist/Limits.app"
case "$mode" in
  run|--verify|--debug|--logs|--telemetry) ;;
  *) echo "Usage: $0 [--verify|--debug|--logs|--telemetry]" >&2; exit 2 ;;
esac
./build.sh "$app"
for pid in $(pgrep -x Limits || true); do
  if [[ "$(ps -p "$pid" -o comm=)" == "$app/Contents/MacOS/Limits" ]]; then
    kill "$pid"
  fi
done
if [[ "$mode" == "--debug" ]]; then
  exec lldb -- "$app/Contents/MacOS/Limits"
fi
/usr/bin/open -n "$app"
case "$mode" in
  --verify) sleep 2; pgrep -x Limits ;;
  --logs) /usr/bin/log stream --info --predicate 'process == "Limits"' ;;
  --telemetry) /usr/bin/log stream --info --predicate 'subsystem == "com.anrilombard.AntigravityLimits"' ;;
esac
