# Runs the Linux helper with files in place of /dev/uinput. Usage: input-harness.py FOLDER work|slow|do|layout ; "slow" types slowly,
# "do" says for each line whether it was taken, "layout" what a stand-in for libxkbcommon was asked to free.
import importlib.util, json, os, sys
spec = importlib.util.spec_from_file_location("helper", os.path.join(os.path.dirname(__file__), "../src/system/helpers/input.py"))
helper = importlib.util.module_from_spec(spec)
sys.dont_write_bytecode = True
spec.loader.exec_module(helper)
folder, how = sys.argv[1:]
if how == "layout":
    from types import SimpleNamespace
    freed, answers = [], {"xkb_context_new": 5, "xkb_keymap_new_from_names": 7, "xkb_keymap_num_levels_for_key": 0}
    names = [*answers, "xkb_keymap_key_get_syms_by_level", "xkb_keysym_to_utf32"]
    library = SimpleNamespace(**{name: (lambda *_, name=name: answers.get(name, 0)) for name in names}, xkb_keymap_unref=lambda one: freed.append(one), xkb_context_unref=lambda one: freed.append(one))
    helper.ctypes.CDLL = lambda name: library
    helper.signs_of("us", "")
    print(json.dumps(freed))
    sys.exit()
calls = []
ioctl = lambda fd, call, value=0: calls.append([call, value.hex() if isinstance(value, bytes) else value])
keyboard = helper.Device(open(folder + "/keyboard", "ab", buffering=0), "keyboard", helper.KEYS, ioctl=ioctl)
pointer = helper.Device(open(folder + "/pointer", "ab", buffering=0), "pointer", helper.BUTTONS, (helper.WHEEL, helper.HWHEEL, helper.WHEEL_FINE, helper.HWHEEL_FINE), (0, 1), ioctl=ioctl)
json.dump({"keys": helper.KEYS, "calls": calls}, open(folder + "/setup", "w"))
hands = helper.Hands(keyboard, pointer, helper.american(), 0.005 if how == "slow" else 0)
lines = open(0, encoding="ascii", errors="replace", newline="\n")
if how in ("work", "slow"):
    hands.work(sys.stdin, helper.say)
else:
    print("".join("1" if hands.do(line) else "0" for line in lines))
