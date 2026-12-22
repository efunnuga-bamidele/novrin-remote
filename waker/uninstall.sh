#!/usr/bin/env bash
# Removes the waker of Novrin Remote. Settings, paired devices and known computers stay, unless --all is given.
set -euo pipefail

prefix="${PREFIX:-/usr/local}"
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != "--all" ) ]]; then
    echo "Usage: sudo ./uninstall.sh [--all]" >&2; exit 2
fi
[[ "$(uname -s)" == Linux ]] || { echo "This is for Linux." >&2; exit 1; }
[[ "${EUID}" -eq 0 ]] || { echo "Put sudo in front of this command." >&2; exit 1; }

echo "Stopping the waker ..."
systemctl disable --now novrin-remote-waker.service || true
echo "Removing the program ..."
rm -rf /etc/systemd/system/novrin-remote-waker.service /etc/systemd/system/novrin-remote-waker.service.d \
    "${prefix}/bin/novrin-remote-waker" "${prefix}/lib/novrin-remote-waker"
systemctl daemon-reload
if [[ "${1:-}" == "--all" ]]; then
    echo "Removing settings, paired devices and known computers ..."
    rm -rf /etc/novrin-remote-waker /var/lib/novrin-remote-waker /var/lib/private/novrin-remote-waker
else
    echo "Kept: /etc/novrin-remote-waker (settings) and /var/lib/novrin-remote-waker (paired devices, known computers)."
    echo "Remove them with --all."
fi
echo "Done. If you opened port 8687 (or the one in your settings) in the firewall, close it again:"
echo "  sudo firewall-cmd --permanent --remove-port=8687/tcp && sudo firewall-cmd --reload"
