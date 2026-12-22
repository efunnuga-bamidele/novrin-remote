# Known faults

- **Windows:** when a program that runs as administrator comes to the front while a key is held from the other device, Windows can say that the key was let go although it was not. Then a key such as Ctrl stays down until somebody presses it at the computer.
- **Linux:** the app cannot tell the input of the other device from that of the person at the computer, so typing there does not win. Disconnect always works. Where the desktop does not tell systemd that it is locked, the lock screen can be seen and typed into.
- **Mac:** while a device is connected, a press by VoiceOver on the switch or on Remove can be taken for one of that device and refused. Disconnect always works, and then the rest does too.
- A home device with many IPv6 addresses can take more than its 3 waiting places, and keep others waiting for some seconds.

What was not tried yet is at the end of the page of each part.
