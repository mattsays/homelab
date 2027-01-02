#!/bin/bash
set -u

NTFY_SERVER="https://ntfy.puccia.org"
NTFY_TOPIC="ups"
UPS="apc@localhost"

send_ntfy() {
  local title="$1"
  local message="$2"
  local priority="${3:-high}"
  local tags="${4:-battery,warning}"

  curl -fsS -m 5 \
    -H "Title: $title" \
    -H "Priority: $priority" \
    -H "Tags: $tags" \
    -d "$message" \
    "${NTFY_SERVER}/${NTFY_TOPIC}" >/dev/null 2>&1 || true
}

log_event() {
  logger -t ups-battery-test "$1"
  echo "[$(date)] $1" >> /var/log/nut-events.log
}

status="$(upsc "$UPS" ups.status 2>/dev/null || true)"
charge="$(upsc "$UPS" battery.charge 2>/dev/null || true)"

if [[ " $status " != *" OL "* ]]; then
  log_event "Battery quick test skipped: UPS not online (status: ${status:-unknown})"
  exit 0
fi

if ! [[ "$charge" =~ ^[0-9]+$ ]] || [ "$charge" -lt 90 ]; then
  log_event "Battery quick test skipped: battery charge too low (${charge:-unknown}%)"
  exit 0
fi

admin_pw="$(awk '$1 == "MONITOR" { print $5; exit }' /etc/nut/upsmon.conf 2>/dev/null || true)"
if [ -z "$admin_pw" ]; then
  log_event "Battery quick test failed: could not read admin password from /etc/nut/upsmon.conf"
  send_ntfy \
    "❌ UPS Battery Test Failed" \
    "Could not read NUT admin credentials on $(hostname -s) to start the scheduled battery test." \
    "high" \
    "battery,warning"
  exit 1
fi

log_event "Starting scheduled UPS quick battery test"
if ! upscmd -u admin -p "$admin_pw" apc test.battery.start.quick >/dev/null 2>&1; then
  log_event "Battery quick test failed: upscmd returned non-zero"
  send_ntfy \
    "❌ UPS Battery Test Failed" \
    "Failed to trigger test.battery.start.quick on $(hostname -s)." \
    "high" \
    "battery,warning"
  exit 1
fi

# Give the UPS a moment to enter the test, then poll until completion (max 90s).
sleep 5
result="unknown"
for _ in $(seq 1 17); do
  result="$(upsc "$UPS" ups.test.result 2>/dev/null || true)"
  if [ "$result" != "Test in progress" ] && [ -n "$result" ]; then
    break
  fi
  sleep 5
done

if [ "$result" = "Done and passed" ]; then
  log_event "Battery quick test passed (${result})"
  exit 0
fi

log_event "Battery quick test FAILED (result: ${result:-unknown})"
send_ntfy \
  "❌ UPS Battery Test Failed" \
  "Scheduled quick battery test on $(hostname -s) returned: ${result:-unknown}." \
  "high" \
  "rotating_light,battery"
exit 1
