# Runs the Linux helper with files in place of /dev/uinput. Usage: input-harness.py FOLDER work|do ; "do" says for each line whether it was taken.
import importlib.util, json, os, sys
spec = importlib.util.spec_from_file_location("helper", os.path.join(os.path.dirname(__file__), "../src/system/helpers/input.py"))
helper = importlib.util.module_from_spec(spec)
sys.dont_write_bytecode = True
spec.loader.exec_module(helper)
folder, how = sys.argv[1:]
calls = []
ioctl = lambda fd, call, value=0: calls.append([call, value.hex() if isinstance(value, bytes) else value])
keyboard = helper.Device(open(folder + "/keyboard", "wb", buffering=0), "keyboard", helper.KEYS, ioctl=ioctl)
pointer = helper.Device(open(folder + "/pointer", "wb", buffering=0), "pointer", helper.BUTTONS, (helper.WHEEL, helper.HWHEEL, helper.WHEEL_FINE, helper.HWHEEL_FINE), (0, 1), ioctl=ioctl)
json.dump({"keys": helper.KEYS, "calls": calls}, open(folder + "/setup", "w"))
hands = helper.Hands(keyboard, pointer, helper.american(), 0)
lines = open(0, encoding="ascii", errors="replace", newline="\n")
if how == "work":
    hands.work(lines, helper.say)
else:
    print("".join("1" if hands.do(line) else "0" for line in lines))
