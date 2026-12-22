"""The pairing code: made by `pair` on this computer's own screen, used once by a device (as in Novrin Home).

`pair` leaves the code in code.json in the state folder (0600, given to the waker's user), and the running waker looks
there when a device comes. The code has to be there in readable form because it is the key of the proofs; it is gone
after its use and worthless after 10 minutes."""

import hashlib
import hmac
import re
import secrets
from urllib.parse import quote

ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
LIFETIME = 600
MAX_TRIES = 5


class Refused(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code, self.message = code, message


def normalise(typed):
    return "".join(typed.split()).replace("-", "").upper().translate(str.maketrans("OIL", "011"))


def is_name(name):
    """1 to 60 characters, no control characters and none that turn the text around: the same rule as in the apps."""
    return (isinstance(name, str) and bool(name.strip()) and len(name) <= 60
            and not re.search("[\x00-\x1f\x7f-\x9f\u2028-\u202e\u2066-\u2069\ud800-\udfff]", name))


def _proof(code, *parts):
    return hmac.new(code.encode(), "|".join(parts).encode(), hashlib.sha256).hexdigest()


def viewer_proof(code, fingerprint, name):
    return _proof(code, "novrin-remote-pair-v1", fingerprint, name)


def host_proof(code, fingerprint, token):
    return _proof(code, "novrin-remote-host-v1", fingerprint, token)


def same(a, b):
    return hmac.compare_digest(a.encode("utf-8", "replace"), b.encode("utf-8", "replace"))


def link(host, port, fingerprint, code):
    return "novrinremote://pair?h=%s&p=%d&f=%s&c=%s" % (quote(host.strip("[]"), safe=":"), port, fingerprint, code)


def new_code(folder, now):
    code = "".join(secrets.choice(ALPHABET) for _ in range(10))
    with folder.lock():
        folder.write_json("code.json", {"code": code, "expires": int(now) + LIFETIME, "tries": 0})
    return code


def use_code(folder, matches, now):
    """The code when matches(code) is true, else Refused. Reading, comparing and counting happen under one lock, so
    many tries at the same time are counted one by one, and a restart does not reset the count."""
    with folder.lock():
        state = folder.read_json("code.json", None)
        if state is None or not 0 < state["expires"] - now <= LIFETIME:
            folder.remove("code.json")
            raise Refused("code_expired", "This code is not valid any more. Make a new one on the waker.")
        if state["tries"] >= MAX_TRIES:
            raise Refused("too_many_tries", "There were too many wrong tries. Make a new code on the waker.")
        if not matches(state["code"]):
            state["tries"] += 1
            folder.write_json("code.json", state)
            raise Refused("wrong_code", "This code is wrong. Look at the waker and type it again.")
        folder.remove("code.json")
        return state["code"]
