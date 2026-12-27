# Novrin Remote

See, control and wake your own computers from another device, at home or through your VPN. Everything goes directly from one to the other, encrypted, and there is no account. Only with “Connect from anywhere”, which is off until you turn it on, it can go through a meeting point that sees neither screen nor keys.

- **Mac** – a native app, in [`macos`](macos/README.md)
- **Windows and Linux** – in [`desktop`](desktop/README.md)
- **Android** – sees, controls and wakes the others, in [`android`](android/README.md)
- **Meeting point** – joins computers in different networks, in [`relay`](relay/README.md)
- **Waker** – a small program for a Linux computer at home that is always on. It wakes your sleeping computers when you are away, in [`waker`](waker/README.md)

## Safe by design

- Letting a computer be seen is off until you turn it on at that computer.
- Only devices you paired with a code get in. A code works once, for ten minutes, and the app does not answer calls from outside your home network or VPN, unless you turn on “Connect from anywhere”: then paired devices, and whoever has the code, come through the meeting point.
- While somebody is connected, a sign with the name and a Disconnect button is on the screen. There is no hidden mode.
- You choose for each device whether it may see, control, and share the clipboard.
- **A device that may control can do nearly everything you can do on that computer.** Give that right only to devices of your own.

Do not open its port to the internet. How the parts talk to each other is in [`docs/design.md`](docs/design.md).

## Start

1. On the computer you want to see, open Novrin Remote, choose **This computer**, turn it on and press **Show a code**.
2. On your other device, choose **Add a computer** and scan the picture, or type the address and the code. Then press **Connect**.

## From anywhere, without a VPN

Mac, Windows and Linux can also reach each other from different networks. For that you need a *meeting point* of your own on the internet, a small program that runs in a free Cloudflare account: [`relay`](relay/README.md) says how. No address is built into the app.

1. On both computers type the address of the meeting point in the settings. The computer you want to see also needs its key: `name#key`.
2. On the computer you want to see, turn on **Connect from anywhere** and show a code. It has 16 characters.
3. On the other one choose **Add a computer**, leave the address empty and type the code.

It can lock a computer but not unlock it: somebody has to type the password there. There is no sound and no sending of files.

## State

Early version. The systems were tested against each other on one Mac, with made-up screens, mouse and keyboard. “Connect from anywhere” was tried through a real meeting point on the internet, with both apps on that Mac. It has not been tried between two real computers, or on a real Windows PC, Linux computer or Android phone. Known faults are in [`docs/known-issues.md`](docs/known-issues.md).
