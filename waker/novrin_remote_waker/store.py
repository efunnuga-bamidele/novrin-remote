"""Everything that is kept: small JSON files and the certificate. All of it 0600 in a 0700 folder (as in Novrin Home)."""

import contextlib
import fcntl
import hashlib
import hmac
import json
import os
import re
import secrets
import ssl
import sys
import tempfile
import time

from .programs import run

SERVICE_FOLDER = "/var/lib/novrin-remote-waker"
MAX_CARDS = 32


class StateError(Exception):
    pass


def default_folder():
    if os.environ.get("STATE_DIRECTORY"):
        return os.environ["STATE_DIRECTORY"].split(":")[0]
    if os.path.lexists(SERVICE_FOLDER):   # installed as a system service: its folder is the right one, not our own
        if os.access(SERVICE_FOLDER, os.W_OK):
            return SERVICE_FOLDER
        raise StateError("The waker runs as a system service here. Put sudo in front of the command.")
    if sys.platform == "darwin":
        return os.path.expanduser("~/Library/Application Support/Novrin Remote Waker")
    return os.path.expanduser("~/.local/state/novrin-remote-waker")


class Folder:
    """The state folder. `pair` and `add` may run as root beside a waker that has its own user, so new files
    are given to the owner of the folder, and changes to shared files happen under one lock."""

    def __init__(self, path):
        self.path = path
        try:
            os.makedirs(path, 0o700, exist_ok=True)
            self.owner = os.stat(path)
            if self.owner.st_uid == os.geteuid():
                os.chmod(path, 0o700)
        except OSError as error:
            raise StateError("The folder %s cannot be used: %s." % (path, error.strerror))

    def file(self, name):
        return os.path.join(self.path, name)

    def _give(self, fd):
        if os.geteuid() == 0 and self.owner.st_uid != 0:
            os.fchown(fd, self.owner.st_uid, self.owner.st_gid)

    @contextlib.contextmanager
    def lock(self):
        flags = os.O_RDWR | os.O_NOFOLLOW | os.O_CLOEXEC
        try:
            fd = os.open(self.file("lock"), flags | os.O_CREAT | os.O_EXCL, 0o600)
            self._give(fd)
        except FileExistsError:
            fd = os.open(self.file("lock"), flags)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            yield
        finally:
            os.close(fd)

    def write(self, name, data):
        fd, temporary = tempfile.mkstemp(prefix=".new-", dir=self.path)   # made 0600, never through a link
        try:
            with os.fdopen(fd, "wb") as file:
                self._give(fd)
                file.write(data)
                file.flush()
                os.fsync(fd)
            os.replace(temporary, self.file(name))
        except BaseException:
            os.unlink(temporary)
            raise

    def write_json(self, name, value):
        self.write(name, json.dumps(value, indent=1).encode())

    def read_json(self, name, default):
        try:
            with os.fdopen(os.open(self.file(name), os.O_RDONLY | os.O_NOFOLLOW), "rb") as file:
                return json.loads(file.read())
        except FileNotFoundError:
            return default
        except (OSError, ValueError) as error:   # not taken as empty: the next change would wipe all paired devices
            raise StateError("The file %s cannot be read (%s)." % (self.file(name), type(error).__name__))

    def remove(self, name):
        with contextlib.suppress(FileNotFoundError):
            os.unlink(self.file(name))


# --- certificate ---

CERTIFICATE = "server.pem"   # key and certificate in one file, so that there is never one without the other
OPENSSL_SETTINGS = """[req]
distinguished_name = name
x509_extensions = extensions
prompt = no
[name]
CN = Novrin Remote Waker
[extensions]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = serverAuth
subjectAltName = DNS:novrin-remote-waker
"""


def certificate(folder):
    """(path, fingerprint). Made on first use."""
    with folder.lock():
        path = folder.file(CERTIFICATE)
        if not os.path.exists(path):
            with tempfile.TemporaryDirectory(prefix=".new-", dir=folder.path) as work:
                key, cert, settings = (os.path.join(work, x) for x in ("key", "cert", "settings"))
                with open(settings, "w") as file:
                    file.write(OPENSSL_SETTINGS)
                if run(["openssl", "genpkey", "-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:P-256", "-pkeyopt",
                        "ec_param_enc:named_curve", "-out", key], 30) is None or \
                   run(["openssl", "req", "-new", "-x509", "-sha256", "-days", "7300", "-config", settings,
                        "-key", key, "-out", cert], 30) is None:
                    raise StateError("The certificate could not be made. Is the program openssl installed?")
                with open(key) as k, open(cert) as c:
                    folder.write(CERTIFICATE, (k.read() + c.read()).encode())
        try:
            with open(path) as file:
                pem = re.search(r"-----BEGIN CERTIFICATE-----.+?-----END CERTIFICATE-----", file.read(), re.S)
            return path, hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem.group())).hexdigest()
        except (OSError, ValueError, AttributeError):
            raise StateError("The certificate %s cannot be read." % path)


# --- paired devices and the computers to wake ---

class Kept:
    """A list in a JSON file. Commands change it while the waker runs, so it is read again whenever it changed."""

    def __init__(self, folder, name):
        self.folder, self.name = folder, name
        self._cache = (None, [])

    def _read(self):
        entries = self.folder.read_json(self.name, [])
        if not isinstance(entries, list) or not all(isinstance(x, dict) for x in entries):
            raise StateError("The file %s cannot be read (not a list)." % self.folder.file(self.name))
        return entries

    def all(self):
        try:
            s = os.stat(self.folder.file(self.name))
        except FileNotFoundError:
            return []
        mark = (s.st_mtime_ns, s.st_ino, s.st_size)
        if self._cache[0] != mark:
            self._cache = (mark, self._read())
        return [dict(x) for x in self._cache[1]]

    def change(self, change):
        """change(entries) gives the new entries and a result."""
        with self.folder.lock():
            entries, result = change(self._read())
            self.folder.write_json(self.name, entries)
        return result


class Devices(Kept):
    """Holds only the SHA-256 of each token."""

    def __init__(self, folder):
        super().__init__(folder, "devices.json")

    def add(self, name, kind):
        token, now = secrets.token_urlsafe(32), int(time.time())
        device = {"id": secrets.token_hex(8), "name": name, "kind": kind, "added": now, "last_seen": now,
                  "token_sha256": hashlib.sha256(token.encode()).hexdigest()}
        self.change(lambda devices: (devices + [device], None))
        return device["id"], token

    def find(self, token):
        digest, found = hashlib.sha256(token.encode("utf-8", "replace")).hexdigest(), None
        for d in self.all():
            if hmac.compare_digest(digest, d["token_sha256"]):
                found = d
        return found

    def has(self, device_id):
        return any(d["id"] == device_id for d in self.all())

    def saw(self, device_id):
        """No device may be turned away because the time of its visit cannot be kept (a full disk)."""
        def change(devices):
            for d in devices:
                if d["id"] == device_id:
                    d["last_seen"] = int(time.time())
            return devices, None
        try:
            self.change(change)
        except (OSError, StateError) as error:
            print("The time of a visit could not be saved: %s" % type(error).__name__, flush=True)

    def remove(self, device_id):
        return self.change(lambda devices: ([d for d in devices if d["id"] != device_id],
                                            any(d["id"] == device_id for d in devices)))


class Cards(Kept):
    """The network cards of the computers that may be woken: [{"name", "mac"}]."""

    def __init__(self, folder):
        super().__init__(folder, "computers.json")

    def name_of(self, mac):
        return next((c["name"] for c in self.all() if c["mac"] == mac), None)

    def add(self, name, mac):
        if self.name_of(mac) == name:
            return

        def change(cards):
            old = [c for c in cards if c["mac"] == mac]
            if not old and len(cards) >= MAX_CARDS:
                raise StateError("This waker already remembers %d computers." % MAX_CARDS)
            for c in old:
                c["name"] = name
            return cards if old else cards + [{"name": name, "mac": mac}], None
        self.change(change)

    def remove(self, name, mac):
        """How many there were. A computer with two cards may stand here twice under one name."""
        def change(cards):
            kept = [c for c in cards if c["name"] != name and c["mac"] != mac]
            return kept, len(cards) - len(kept)
        return self.change(change)
