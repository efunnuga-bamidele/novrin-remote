#!/usr/bin/env bash
# Installs the waker of Novrin Remote on Linux with systemd. Run it again to update.
# PREFIX (default /usr/local) and DESTDIR (for packages: only copies, starts nothing) can be set.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
prefix="${PREFIX:-/usr/local}"
dest="${DESTDIR:-}"
settings=/etc/novrin-remote-waker/config.json
[[ $# -eq 0 ]] || { echo "Usage: sudo ./install.sh" >&2; exit 2; }
if [[ -z "${dest}" ]]; then
    [[ "$(uname -s)" == Linux ]] || { echo "This installs the waker on Linux. See README.md." >&2; exit 1; }
    [[ "${EUID}" -eq 0 ]] || { echo "Put sudo in front of this command." >&2; exit 1; }
    for program in python3 openssl ip systemctl; do
        command -v "${program}" >/dev/null || { echo "The program ${program} is missing. Install it first." >&2; exit 1; }
    done
fi

echo "Copying the program to ${prefix} ..."
umask 022
mkdir -p "${dest}${prefix}/bin" "${dest}${prefix}/lib/novrin-remote-waker/novrin_remote_waker" "${dest}/etc/systemd/system"
cp "${here}"/novrin_remote_waker/*.py "${dest}${prefix}/lib/novrin-remote-waker/novrin_remote_waker/"
cp "${here}/novrin-remote-waker" "${dest}${prefix}/bin/novrin-remote-waker"
chmod 755 "${dest}${prefix}/bin/novrin-remote-waker"
sed "s|^ExecStart=/usr/bin/|ExecStart=${prefix}/bin/|" "${here}/novrin-remote-waker.service" \
    > "${dest}/etc/systemd/system/novrin-remote-waker.service"

if [[ -e "${dest}${settings}" ]]; then
    echo "Your settings in ${settings} stay as they are."
else
    echo "There are no settings yet, and none are needed. README.md shows what can go into ${settings}."
fi
[[ -z "${dest}" ]] || exit 0

echo "Starting the waker, now and with every start of the computer ..."
systemctl daemon-reload
systemctl enable novrin-remote-waker.service
systemctl restart novrin-remote-waker.service
sleep 2
echo
"${prefix}/bin/novrin-remote-waker" check || echo "The waker is installed, but not ready yet: see the line above."

if command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
    port="$(python3 -c 'import json, sys; print(int(json.load(open(sys.argv[1])).get("port", 8687)))' "${settings}" 2>/dev/null || echo 8687)"
    echo
    echo "A firewall is on. To let your other devices reach the waker, run:"
    echo "  sudo firewall-cmd --permanent --add-port=${port}/tcp && sudo firewall-cmd --reload"
fi
echo
echo "Done. Pair your first device with:  sudo ${prefix}/bin/novrin-remote-waker pair"
