"""Moves the mouse and types on Linux, through /dev/uinput. Reads the lines that sink.js describes and refuses every other one.
When the line in closes, a text that is still being typed stops, every key and button is let go, and the program ends."""
import ctypes, fcntl, os, queue, re, struct, subprocess, sys, threading, time

EV_SYN, EV_KEY, EV_REL, EV_ABS = 0, 1, 2, 3
WHEEL, HWHEEL, WHEEL_FINE, HWHEEL_FINE = 8, 6, 11, 12
SET_EV, SET_KEY, SET_REL, SET_ABS = 0x40045564, 0x40045565, 0x40045566, 0x40045567
SETUP, ABS_SETUP, CREATE = 0x405C5503, 0x401C5504, 0x5501
BUTTONS = (0x110, 0x111, 0x112)
# Every key but Power, Sleep and WakeUp.
KEYS = [code for code in range(1, 249) if code not in (116, 142, 143)]
CTRL, SHIFT, ALTGR, SPACE = 29, 42, 100, 57
LINE = re.compile(r"(?:m ([0-9]{1,5}) ([0-9]{1,5})|b ([0-2]) ([01])|s (-?[0-9]{1,5}) (-?[0-9]{1,5})|k ([0-9]{1,3}) ([01])|u ([0-9A-F]{2,6}))\n")


class Device:
    def __init__(self, file, name, keys, relative=(), absolute=(), ioctl=fcntl.ioctl):
        self.file, self.down = file, set()
        fd = file.fileno()
        for kind, call, codes in ((EV_KEY, SET_KEY, keys), (EV_REL, SET_REL, relative), (EV_ABS, SET_ABS, absolute)):
            if codes:
                ioctl(fd, SET_EV, kind)
            for code in codes:
                ioctl(fd, call, code)
        for code in absolute:
            ioctl(fd, ABS_SETUP, struct.pack("H2x6i", code, 0, 0, 65535, 0, 0, 0))
        ioctl(fd, SETUP, struct.pack("4H80sI", 0x06, 0x4E56, len(keys), 1, name.encode(), 0))
        ioctl(fd, CREATE)

    def send(self, *events):
        self.file.write(b"".join(struct.pack("llHHi", 0, 0, *event) for event in (*events, (EV_SYN, 0, 0))))

    def press(self, code, down):
        if down == (code in self.down):
            return
        (self.down.add if down else self.down.discard)(code)
        self.send((EV_KEY, code, int(down)))

    def release(self):
        for code in sorted(self.down):
            self.press(code, False)


def american():
    signs = {" ": (SPACE, ())}
    for first, plain, shifted in ((2, "1234567890-=", "!@#$%^&*()_+"), (16, "qwertyuiop[]", "QWERTYUIOP{}"), (30, "asdfghjkl;'`", 'ASDFGHJKL:"~'), (43, "\\zxcvbnm,./", "|ZXCVBNM<>?")):
        for i, (one, other) in enumerate(zip(plain, shifted)):
            signs[one], signs[other] = (first + i, ()), (first + i, (SHIFT,))
    return signs


def ask(*command):
    try:
        return subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=1).stdout.decode("ascii", "ignore")
    except (OSError, subprocess.SubprocessError):
        return ""


def layout_name():
    """The layout in use as (layout, variant): GNOME's, else what X was told, else the one of the system, else American."""
    if "GNOME" in os.environ.get("XDG_CURRENT_DESKTOP", ""):
        for key in ("mru-sources", "sources"):
            found = re.search(r"\('xkb', '([\w-]+)(?:\+([\w-]+))?'\)", ask("/usr/bin/gsettings", "get", "org.gnome.desktop.input-sources", key))
            if found:
                return found[1], found[2] or ""
    told = ask("/usr/bin/setxkbmap", "-query")
    try:
        with open("/etc/default/keyboard", encoding="ascii", errors="ignore") as file:
            system = file.read()
    except OSError:
        system = ""
    for text, layout, variant in ((told, r"layout:\s*([\w-]+)", r"variant:[ \t]*([\w-]*)"), (system, r'XKBLAYOUT="?([\w-]+)', r'XKBVARIANT="?([\w-]*)')):
        found, more = re.search(layout, text), re.search(variant, text)
        if found:
            return found[1], more[1] if more else ""
    return "us", ""


def signs_of(layout, variant):
    """What each key of a layout types, from the system's own libxkbcommon. Without it, the American keys."""
    try:
        xkb = ctypes.CDLL("libxkbcommon.so.0")
        pointer, number = ctypes.c_void_p, ctypes.c_uint32
        for name, back, takes in (("xkb_context_new", pointer, [ctypes.c_int]), ("xkb_keymap_new_from_names", pointer, [pointer, pointer, ctypes.c_int]), ("xkb_keymap_num_levels_for_key", number, [pointer, number, number]),
                                  ("xkb_keymap_key_get_syms_by_level", ctypes.c_int, [pointer, number, number, number, pointer]), ("xkb_keysym_to_utf32", number, [number])):
            getattr(xkb, name).restype, getattr(xkb, name).argtypes = back, takes
        names = (ctypes.c_char_p * 5)(None, None, layout.encode(), variant.encode(), None)
        keymap = xkb.xkb_keymap_new_from_names(xkb.xkb_context_new(0), names, 0)
        signs = {}
        for level, held in enumerate(((), (SHIFT,), (ALTGR,), (SHIFT, ALTGR))) if keymap else ():
            for code in range(2, 90):
                if level < xkb.xkb_keymap_num_levels_for_key(keymap, code + 8, 0):
                    found = ctypes.POINTER(number)()
                    if xkb.xkb_keymap_key_get_syms_by_level(keymap, code + 8, 0, level, ctypes.byref(found)) == 1:
                        point = xkb.xkb_keysym_to_utf32(found[0])
                        if point >= 32 and point != 127 and not 71 <= code <= 83:
                            signs.setdefault(chr(point), (code, held))
        return signs if "u" in signs else american()
    except (OSError, AttributeError):
        return american()


class Hands:
    def __init__(self, keyboard, pointer, signs=None, pause=0.001):
        self.keyboard, self.pointer, self.fixed, self.pause = keyboard, pointer, signs, pause
        self.signs, self.looked, self.rest, self.over = signs, 0, [0, 0], threading.Event()

    def do(self, line):
        """One line. False when it was refused."""
        found = LINE.fullmatch(line)
        if not found:
            return False
        x, y, button, pressed, dx, dy, key, down, sign = found.groups()
        if x:
            if int(x) > 65535 or int(y) > 65535:
                return False
            self.pointer.send((EV_ABS, 0, int(x)), (EV_ABS, 1, int(y)))
        elif button:
            self.pointer.press(BUTTONS[int(button)], pressed == "1")
        elif dx:
            self.scroll(int(dx), int(dy))
        elif key:
            if int(key) not in KEYS:
                return False
            self.keyboard.press(int(key), down == "1")
        else:
            point = int(sign, 16)
            if point < 32 or 127 <= point < 160 or 0xD800 <= point < 0xE000 or point > 0x10FFFF:
                return False
            self.type(chr(point))
        return True

    def scroll(self, *units):
        events = []
        for i, (fine, coarse) in enumerate(((HWHEEL_FINE, HWHEEL), (WHEEL_FINE, WHEEL))):
            if units[i]:
                events.append((EV_REL, fine, units[i]))
            self.rest[i] += units[i]
            notches = int(self.rest[i] / 120)
            self.rest[i] -= notches * 120
            if notches:
                events.append((EV_REL, coarse, notches))
        if events:
            self.pointer.send(*events)

    def tap(self, code, held=()):
        for one, down in [(one, True) for one in held] + [(code, True), (code, False)] + [(one, False) for one in reversed(held)]:
            self.keyboard.press(one, down)
            time.sleep(self.pause)

    def type(self, sign):
        if not self.fixed and time.monotonic() - self.looked > 5:
            self.signs = signs_of(*layout_name())
        self.looked = time.monotonic()
        if sign in self.signs:
            return self.tap(*self.signs[sign])
        self.tap(self.signs["u"][0], (CTRL, SHIFT))
        for digit in format(ord(sign), "x"):
            if digit in self.signs:
                self.tap(*self.signs[digit])
        self.tap(SPACE)

    def work(self, lines, say):
        """Until the line in closes. Another thread reads, so the end is seen in the middle of a long text."""
        waiting = queue.Queue()

        def read():
            for line in lines:
                waiting.put(line)
            self.over.set()
            waiting.put(None)

        threading.Thread(target=read, daemon=True).start()
        say("ready")
        try:
            while True:
                line = waiting.get()
                if line is None or (self.over.is_set() and line.startswith("u")):
                    if line is None:
                        break
                    continue
                self.do(line)
        finally:
            self.keyboard.release()
            self.pointer.release()


def say(word):
    try:
        print(word, flush=True)
    except OSError:
        pass


def main():
    try:
        files = [open("/dev/uinput", "wb", buffering=0) for _ in range(2)]
        keyboard = Device(files[0], "Novrin Remote keyboard", KEYS)
        pointer = Device(files[1], "Novrin Remote pointer", BUTTONS, (WHEEL, HWHEEL, WHEEL_FINE, HWHEEL_FINE), (0, 1))
    except OSError:
        say("denied")
        return 1
    time.sleep(0.5)  # until the desktop has seen both
    Hands(keyboard, pointer).work(open(0, encoding="ascii", errors="replace", newline="\n"), say)
    return 0


if __name__ == "__main__":
    sys.exit(main())
