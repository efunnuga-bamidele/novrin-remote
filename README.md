# Novrin Remote

See, control and wake your own computers from another device, at home or through your VPN. Everything goes directly from one to the other, encrypted, and there is no account. Only with “Connect from anywhere”, which is off until you turn it on, it can go through a meeting point that sees neither screen nor keys.

- **Mac** – a native app, in [`macos`](macos/README.md)
- **Windows and Linux** – in [`desktop`](desktop/README.md)
- **Android** – sees, controls and wakes the others, in [`android`](android/README.md)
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

It can lock a computer but not unlock it: somebody has to type the password there. There is no sound and no sending of files.

## State

Early version. The systems were tested against each other on one Mac, with made-up screens, mouse and keyboard. It has not been tried between two real computers, or on a real Windows PC, Linux computer or Android phone. Known faults are in [`docs/known-issues.md`](docs/known-issues.md).
