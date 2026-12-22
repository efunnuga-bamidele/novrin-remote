# Novrin Remote for Windows and Linux

See, control and wake your own computers from your other devices. Off until its owner turns it on at the computer itself, only for paired devices, and never without a visible sign. The design is in [../docs/design.md](../docs/design.md). There is no window yet; `src/system/index.js` gives a host the real parts of both systems.

- `npm test`: everything that runs without Electron.
- `npm run try:engine`: a hidden run inside Electron with a small web page in place of a screen. Nothing of the computer is taken, moved or typed.

## What works where, honestly

**Windows 10 and 11.** One PowerShell process with a fixed script moves the mouse and types.
- It cannot reach windows that run as administrator, the lock screen or permission questions, and Windows does not always say so.
- When such a window or the lock screen comes to the front while the viewer holds a key, Windows can refuse to let the key go. It is tried again until Windows takes it, but for one second only when the app quits or this computer is no longer to be seen. Where Windows claims to have taken it and has not, the key stays down until somebody presses it at the computer.
- Where a company's rules forbid PowerShell scripts, the computer can be seen but not controlled; the app says so.
- Somebody at the computer wins for one second. There is no keyboard hook, so while the viewer moves the mouse without a break, only the mouse at the computer is noticed; typing there is noticed at the next short break.

**Linux.** Needs Python 3 and the rule `linux/60-novrin-remote.rules` in `/usr/lib/udev/rules.d` (from the package) or `/etc/udev/rules.d` (by hand), and then signing in again.
- Under Wayland other windows could cover the sign that somebody is watching. So the app starts itself once more under X11 (Xwayland) there. Without Xwayland this computer cannot be shown; it can still see the others.
- Under Wayland the desktop itself asks which screen may be seen, after each start, and shows its own sign for as long as the host is on. Which screen was chosen is only known from its size: with two screens of the same size the pointer can land on the wrong one.
- Text is typed through the keyboard layout in use, as GNOME, X11 or `/etc/default/keyboard` tell it. Where none of them does, an American keyboard is assumed and other layouts get wrong letters. Caps Lock at the computer turns letters around.
- Characters that are not on the layout (é on an American keyboard, emoji) are typed with Ctrl+Shift+U. Only programs with GTK or IBus understand that; in others, such as many Qt programs and terminals, a "u" with digits or nothing appears. Send such text with the clipboard instead.
- The app cannot tell the viewer's input from that of somebody at the computer, so **the person at the computer does not win by typing**. Disconnect always works.
- Locking is noticed only where the desktop tells systemd (GNOME and KDE do). Elsewhere systemd answers "not locked", and the lock screen can be seen and typed into like any other screen. Where systemd gives no answer at all, the app takes the computer for locked.

## Not tried yet

Nothing here ran on a real Windows or Linux computer so far: not the C# text (only checked for its form), not a real `/dev/uinput`, not the capture of a real screen, not the Wayland question, not lock and sleep. Taking the screen through the Wayland portal while the app itself runs under Xwayland is untested, and so is starting the AppImage once more.
