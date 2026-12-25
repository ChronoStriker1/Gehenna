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

exec /usr/bin/pkill -USR1 -f 'gehenna-daemon-mode|GehennaDaemon'
