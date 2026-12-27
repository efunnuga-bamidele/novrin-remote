# Novrin Remote for Mac

See, control and wake your own computers from this Mac, and let your own devices see this Mac. Everything is encrypted from one to the other. At home and through your VPN it goes directly. If you turn on **Connect from anywhere**, it goes through a meeting point on the internet that you choose, which cannot read it. There is no account.

## See another computer

1. On the other computer, open Novrin Remote, choose **This computer**, turn it on and press **Show a Code**.
2. On this Mac, choose **My computers** and type the address and the code, or open the link. A link only asks a question. A code of 16 characters is enough alone: leave the address empty, and type the meeting point if this Mac asks for it.

Then press **Connect**. Click the picture to use the mouse and keyboard there; Control-Option-Command gives them back to this Mac. While the picture has them, shortcuts such as Command-Q also go to the other computer.

**Wake** sends a wake signal to a sleeping computer. That works only from inside your home network, so when you are away another paired computer at home, or the small `waker` for Linux, has to send it. Not every computer can be woken; it often has to be turned on in its settings first.

## Let your devices see this Mac

It is off until you turn it on under **This computer**. Then:

- Only devices you paired with a code get in, and only from your home network or VPN, unless you turn on **Connect from anywhere**. It is off at first and needs the address of a meeting point, the same one on all your computers. The meeting point sees when and from where you connect, but neither the screen nor what you type.
- While one is connected, a sign with its name and a Disconnect button stays on every screen. There is no hidden mode.
- You choose for each device whether it may see the screen, use the mouse and keyboard, and share the clipboard (off at first).
- A connected device cannot use Novrin Remote itself, only its Disconnect button, so it cannot simply click itself more rights.
- A device that may use the mouse and keyboard can do nearly everything else you can do on this Mac, also in Terminal and System Settings. Give that right only to devices you trust like this Mac.
- Keys, text, pictures and the clipboard are never written down. The last 200 connections are.

macOS asks for two permissions, in System Settings, Privacy & Security:

- **Screen Recording**, so that your devices can see the screen
- **Accessibility**, so that they can use the mouse and keyboard

It may also ask about the **local network** and the **Keychain**. The app is not signed with a paid Apple account, so macOS refuses it the first time (choose Open Anyway in Privacy & Security) and may ask for the permissions again after an update.

## What this version cannot do

- Unlock a computer: somebody has to type the password there
- Sound, files, printing, and more than one viewer at a time

## Not tried yet

It was tested with pretend screens and keyboards. Still to be tried by hand: the real screen and input of a Mac, several screens, a second real computer, a real wake signal, and VoiceOver.

## Build

Needs macOS 14 or later, Xcode 16 or later, and [novrin-kit](https://github.com/efunnuga-bamidele/novrin-kit) in the folder next to the one of Novrin Remote.

```bash
cd macos
swift test
../../novrin-kit/scripts/package-app.sh .
```

In a debug build, `NOVRIN_DEMO=1` shows examples, `NOVRIN_SNAPSHOT=<file.png>` draws the window into a file, and `NOVRIN_SELFTEST=<empty folder>` drives the app against pretend computers and ends with code 0 when all was right.
