# Novrin Remote: design

See, control and wake your own computers from another device, on the home network or over the Novrin VPN.
No account, no server of ours, nothing goes over the internet outside the VPN.

| Part | Folder | Role |
|---|---|---|
| Mac app | `macos/` (Swift, `../novrin-kit`) | can be controlled, and controls |
| Windows and Linux app | `desktop/` (Electron) | can be controlled, and controls |
| Android app | `android/` (Kotlin, Compose) | controls only |
| Waker | `waker/` (Python 3.9+, standard library) | runs on the always-on home server; only wakes |

Words: the **host** is the computer that is seen; the **viewer** is the device in your hand.

## Safety, before everything else

1. A host listens only after its owner turned on "Let my devices see this computer" **on that computer**. It is off after installing.
2. Only callers from the home network or the VPN (loopback, 10/8, 172.16/12, 192.168/16, 169.254/16, 100.64/10, fc00::/7, fe80::/10).
3. Only paired devices. Pairing needs a code read from the host's own screen, and the host's owner sees which device was paired.
4. While somebody is connected the host shows it all the time (menu bar or tray in another colour, and a small panel on top: "My phone sees this screen" with **Disconnect**). There is no hidden or silent mode and no setting for one.
5. Every device has its own rights: `see`, `control`, `clipboard`. New devices get `see` and `control`; `clipboard` is off. The host enforces them, whatever the viewer asks. While a device is connected its clicks reach the app of the host too: so no pairing code is shown then, and no right is added (the Mac knows such clicks and ignores them in its own windows). `control` still means acting as the person who is signed in there. So a device can reach the files of the app and other programs: give `control` only to devices of your own.
6. Moving the mouse or typing on the host itself always wins: the viewer's input is ignored for 1 second after it, and text and keys until the viewer has paused for a second, so that no half command runs (where the system lets the host tell the two apart; otherwise say so).
7. When a connection ends, for whatever reason, every key and button that is still down is released.
8. The host keeps a list of the last 200 connections (who, when, how long) and shows it. Lines that only wake count as one for each device, with their number. Keys, text, clipboard and pictures are never written down anywhere.
9. No file transfer, no command running, no microphone, no camera, no login on a locked screen in this version.

## Connection

TCP port 8687, TLS 1.2+, one connection for everything. The certificate is self-made (EC P-256); its fingerprint is the lower-case
hex SHA-256 of the DER certificate, and viewers accept exactly the one they paired with. The check comes before the viewer sends anything.

Every message is a frame: 1 byte type, 4 bytes length (big endian), then the content. Type 1: JSON (at most 64 KB; 1 MB for `clipboard`). Type 2: picture (at most 16 MB, only host to viewer).
A wrong type, a too long frame or broken JSON ends the connection. JSON messages have `"t"`. Unknown `t` and unknown fields are ignored.
Before `welcome` a connection may live 10 seconds and send at most 4 KB. At most 8 such connections at once, of those 3 per address, and 4 a second per address.

Both sides send `{"t":"ping","n":1}` every 5 s and answer with `{"t":"pong","n":1}`. Nothing heard for 15 s: the connection is dead.

### Pairing (as in Novrin Home)

Code: 10 characters of `0123456789ABCDEFGHJKMNPQRSTVWXYZ`, shown as `ABCDE-FGHJK`, 10 minutes, once, dead after 5 wrong tries.
Link: `novrinremote://pair?h=<host>&p=<port>&f=<fingerprint>&c=<code>` (also as QR code). Viewers ignore case, spaces and dashes; O is 0, I and L are 1.

- viewer: `{"t":"pair","v":1,"name":"My phone","kind":"android","proof":"<hmac>"}`; kind is `mac`, `windows`, `linux` or `android`
- host: `{"t":"paired","token":"...","device_id":"...","host_name":"...","system":"mac","mac":["aa:bb:cc:dd:ee:ff"],"proof":"<hmac>"}` or `error`; then it closes.

HMAC-SHA256 in lower-case hex, key = the code: viewer `novrin-remote-pair-v1|<fingerprint seen>|<name>`, host `novrin-remote-host-v1|<fingerprint>|<token>`.
Tokens: 32 random bytes, base64url without padding; the host keeps only the SHA-256. Viewers keep them in the system's safe place and check the host's proof first.

### Session

- viewer: `{"t":"hello","v":1,"token":"...","codecs":["jpeg"],"max_side":2560}`
- host: `{"t":"welcome","host_name":"...","system":"windows","rights":["see","control"],"screens":[{"id":"1","name":"Main","width":2560,"height":1440,"main":true}],"mac":[...],"state":"open"}`; `state` is `open` or `locked` (then no pictures, and the viewer says so).
- host, when they change: `{"t":"screens",...}`, `{"t":"rights","rights":[...]}`, `{"t":"state","state":"locked"}`
- viewer: `{"t":"view","screen":"1","max_side":1600,"quality":60,"fps":15}` starts or changes the picture; `{"t":"pause"}` stops it (app in the background).
- either: `{"t":"bye","why":"..."}` before closing. Host errors: `{"t":"error","code":"...","message":"plain words"}` with `unauthorized`, `wrong_code`, `code_expired`, `too_many_tries`, `not_home_network`, `busy`, `no_screen_permission`, `internal`.

One viewer at a time. Another paired viewer gets `busy`, and may send `{"t":"hello",...,"take_over":true}` after asking its user; the first gets `bye`.

### Pictures (type 2)

Header of 24 bytes, big endian, then one JPEG:
`u32 number, u8 screen index, u8 flags (1 = whole picture, 2 = last part of this number), u16 reserved, u16 width, u16 height of the whole picture as sent, u16 x, u16 y, u16 w, u16 h of this part, u32 milliseconds since the session began`.
The first picture after `view`, and after any change of size, is a whole one. A whole one is a single part that covers everything. Later ones may be only the parts that changed. The viewer answers each last part with
`{"t":"seen","number":N}`; the host has at most 2 unanswered numbers on the way and drops newer screens instead of queueing them, so a slow line means fewer pictures, never old ones.
From the time between sending and `seen` the host lowers quality first (to 35), then size (to 0.5), then rate (to 4 a second), and goes back up slowly. Nothing changed: nothing is sent.
The mouse pointer is part of the picture.

### Input (viewer to host, only with `control`)

Positions are fractions of the chosen screen, 0 to 1, so sizes never matter. The host clamps them.
- `{"t":"move","x":0.5,"y":0.25}`; `{"t":"button","button":"left","down":true,"x":..,"y":..,"clicks":1}` (`left`, `right`, `middle`); `{"t":"scroll","dx":0,"dy":-3}` in lines, positive = content moves down/right as on a wheel turned up/left
- `{"t":"key","key":"KeyA","down":true}`: the W3C `KeyboardEvent.code` names, by place on the keyboard. Modifiers are keys of their own (`MetaLeft`, `ControlLeft`, `AltLeft`, `ShiftLeft`...)
- `{"t":"text","text":"héllo 👋"}`: types these characters whatever the keyboard layout is; at most 1000. Phones use this for the on-screen keyboard.
- `{"t":"clipboard","text":"..."}` both ways, only with `clipboard`, only plain text, only when the user pressed "Send clipboard", never by itself.
- `{"t":"action","action":"lock"}`, `"sleep"`.
At most 500 input messages a second; more are dropped.

### Waking

A magic packet (6 x FF, 16 x MAC) to UDP 9 and 7. It has to start in the home network; a VPN does not carry it. So a viewer
1. sends it itself to the broadcast addresses of its own private networks, and
2. asks every waker and every host it is paired with that can be reached: `{"t":"hello",...,"for":"wake"}`, then `{"t":"wake","mac":"aa:bb:cc:dd:ee:ff"}` gives `{"t":"woken"}`.
A helper sends only to MAC addresses that a user of that helper confirmed: paired hosts tell theirs, wakers get theirs with `novrin-remote-waker add <name> <mac>` or from the viewer with `{"t":"remember","name":"...","mac":"..."}` (at most 32). At most 1 wake a second.
Then the viewer tries to connect for 90 seconds and says what it is doing. It cannot know whether the packet arrived, and says so if nothing comes back: waking must be on in the computer's BIOS and network settings, Macs wake only from sleep, and Wi-Fi often does not work.

The waker speaks this same protocol with the same pairing, answers `welcome` with `"system":"waker"`, no screens and no rights, and refuses everything but `wake`, `remember` and `bye`.

### Details that every side has to do the same way

- `remember` is answered with `{"t":"remembered"}`. `wake` for a MAC the helper does not know gives the error `unauthorized`, more than one a second gives `busy`; the line stays open after both.
- `why` in `bye` is `off`, `disconnected`, `taken_over` or `removed`. Anything else counts as `disconnected`.
- `no_screen_permission` after `view` does not end the session; every other error before `welcome` does.
- KB and MB are 1024-based. "1000 characters" are Unicode code points; longer texts are ignored whole. Where a host types slowly, at most 10000 characters wait; what goes beyond is ignored whole too. After a text or a key was lost for any reason, all text and keys are ignored until the viewer pauses for a second, so that no Enter runs half a command. Text that waits is dropped when `control` is taken away, on lock, and at the end.
- At most 3 connections of one address wait for `hello` or `pair` at a time.
- The first five wrong codes give `wrong_code`, then `too_many_tries` until a new code is shown.
- Screen `width` and `height` are pixels.
- The viewer may fetch the host's clipboard when its user presses "Get clipboard": `{"t":"get_clipboard"}`, answered with `clipboard` (empty text when there is no text). Only with `clipboard`; otherwise it is ignored.
- A device that connects again takes the place of its own older session without `take_over`.
- Letting go of a key or button always gets through, whatever the limits.
- `welcome` and `state` hold `"input":false` while the device may control but the computer does not let the app (a permission is missing). Without the field it works. `state` is sent again when that changes. The viewer says "This computer does not allow control yet. Allow it there in the settings."
- After a viewer sends `lock` or `sleep` its input is ignored at once, until the host really is open again.
- Lines that only wake count in the list of connections, not in the visible sign; at most 8 at once.

## What each system allows

| Host | See | Control | Limits |
|---|---|---|---|
| Mac 14+ | ScreenCaptureKit | CGEvent | The owner allows Screen Recording and Accessibility once in System Settings; the app explains, opens the page and never pretends |
| Windows 10+ | desktopCapturer | `SendInput` through a helper started once | Not over windows that run as administrator, nor on the lock screen or permission questions |
| Linux | the desktop's own "share this screen" question (Wayland portal) | `/dev/uinput`, allowed by a udev rule from the package | The question has to be answered at the computer after each start of the app |

## What every app shows

**My computers**: each with its state in words ("Ready", "Asleep or off", "Not reached"), Connect, Wake, rename, forget; add by link, QR code or address and code.
**Session**: the picture, fitted or real size, choice of screen, view only, special keys (Ctrl, Alt, Win/Command, Esc, Tab, arrows, F keys, Ctrl+Alt+Del where possible), send clipboard, lock, and always Disconnect. When the line breaks: grey picture, "Connecting again…", up to 60 s.
Android: one finger moves the pointer (touchpad) or touches directly (a switch). Tap = click, two-finger tap = right click. Touching directly, a long press is a right click too and moving drags; on the touchpad a long press holds the button and drags. Two fingers scroll, or move the picture when it is zoomed; pinch zooms. A row of special keys above the keyboard.
Android: after 5 minutes in the background the app says bye and disconnects, so that the computer is free for others; coming back, people read why and can connect again.
**This computer** (hosts): the switch, code and QR code, devices with their rights, who is connected now, past connections, what is still missing (permissions).
Look and words as in Novrin Home (`../novrin-home/docs/design.md`); palette pink: main `#C0286F`, deep `#7C1650`, dark `#35071F`, bright `#FF9CCB`.

## Later, not now

H.264 pictures, sound, files, several viewers, Android as host, the lock screen, resuming by itself after a restart on Linux.
