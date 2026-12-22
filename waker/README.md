# Novrin Remote waker

A small program for the computer at home that is always on. When one of your paired devices asks for it, it sends the
wake signal (Wake-on-LAN) to your sleeping computers. That has to start inside the home network: a VPN does not carry
it. The waker can do nothing else. It shows no screen, takes no input and wakes only computers it was told about, at
most 32 and at most one a second. It answers at home and over the VPN, never to the rest of the internet.

It needs Linux, Python 3.9 or newer and the programs `openssl` and `ip` (iproute2), nothing else.

## Install

```
sudo ./install.sh
sudo novrin-remote-waker pair
```

Then add the waker in Novrin Remote on your phone or computer with the link, the QR code (shown when `qrencode` is
installed) or the address and the code. From then on that device asks the waker by itself whenever you press Wake, and
tells it the network card of the computer you want to wake.

The installer says what it does. When a firewall is on, it prints the command that opens the port; it does not run it.
`sudo ./uninstall.sh` removes the program again, and with `--all` also settings, paired devices and known computers.

## Commands

| Command | Does |
|---|---|
| `run` | starts the waker |
| `pair [--host ADDRESS]` | makes a code for one device: works once, for 10 minutes, and is dead after 5 wrong tries. `--host` puts another address in the link, for example the one in the VPN |
| `add NAME MAC` | lets paired devices wake this computer: `add "Office PC" aa:bb:cc:dd:ee:ff` |
| `list` | lists the computers that can be woken |
| `remove NAME` or `remove MAC` | does not wake it any more |
| `devices` | lists the paired devices |
| `unpair ID` | takes the access away from one device, at once |
| `check` | shows port, networks and whether the waker runs. Sends nothing |

When the waker runs as a system service, put `sudo` in front of all of them.

## Settings

All of them are optional, in `/etc/novrin-remote-waker/config.json`. Restart the waker after a change:
`sudo systemctl restart novrin-remote-waker`.

```json
{"name": "Home server", "port": 8687, "bind": ""}
```

- `port`: the Novrin Remote app uses 8687 too. When this computer also runs the app and lets itself be seen, give the
  waker another port, for example 8688. After a change of the port, pair your devices again.
- `bind`: answer only on this address. Empty means all.

## When a computer does not wake up

Nobody can tell whether the signal arrived. Look at `sudo novrin-remote-waker check`: the network of the sleeping
computer must be in the list. Waking must be on in its BIOS and network settings. Macs wake only from sleep. Wi-Fi often
does not work. The signal goes to UDP ports 9 and 7 of the broadcast address of every private network of this computer.

## Where things are

Paired devices, known computers and the certificate are in `/var/lib/novrin-remote-waker` (service) or
`~/.local/state/novrin-remote-waker` (started by hand). Only the waker's own user can read them. Of every device only
the SHA-256 of its key is kept, never the key. If `server.pem` is deleted, the waker makes a new certificate and every
device has to be paired again.

Messages: `journalctl -u novrin-remote-waker`. They name devices and computers, never codes or keys.

## Tests

`python3 -m unittest discover -s tests`. They use only 127.0.0.1 and never send a wake signal into a network.
