#!/bin/sh
set -eu

if [ "${1:-}" = "--sudo-probe" ]; then
  exit 0
fi

if [ "$(/usr/bin/id -u)" -ne 0 ]; then
  if [ "${GEHENNA_SKIP_SUDO:-0}" != "1" ]; then
    if /usr/bin/sudo -n "$0" --sudo-probe >/dev/null 2>&1; then
      exec /usr/bin/sudo -n "$0" "$@"
    fi
    echo "sudo required: run 'sudo $0' once or add a sudoers rule."
    exit 1
  fi
fi

find_daemon_pids() {
  /usr/bin/pgrep -x GehennaDaemon 2>/dev/null || true
  for PID in $(/usr/bin/pgrep -x GehennaApp 2>/dev/null || true); do
    ARGS="$(/bin/ps -ww -p "$PID" -o args= 2>/dev/null || true)"
    case " $ARGS " in
      *" --gehenna-daemon-mode "*)
        printf '%s\n' "$PID"
        ;;
    esac
  done
}

DAEMON_PIDS="$(find_daemon_pids)"
if [ -z "$DAEMON_PIDS" ]; then
  exit 1
fi
exec /bin/kill -TERM $DAEMON_PIDS
