"""The waker's side of the Novrin Remote protocol (docs/design.md): pair, hello, wake, remember, bye. No request changes
anything else on this computer, runs a program with words of the caller, or reads a file for it."""

import errno
import json
import socket
import socketserver
import ssl
import threading
import time

from . import pairing
from .pairing import Refused
from .store import Cards, Devices, StateError
from .wake import allowed, normalise_mac, plain, wake

HEAD = 5
MAX_JSON = 64 * 1024        # the 1 MB for "clipboard" does not count here: a waker has none
KINDS = ("mac", "windows", "linux", "android")


class Limits:
    early_seconds = 10      # from the first byte of the handshake to `welcome`, in total
    early_bytes = 4096
    early = 8               # connections without `welcome` at once,
    early_per_address = 4   # of these from one address, so that one silent device cannot take all places,
    strangers = 2           # and from everywhere outside together: they only get a refusal
    per_second = 4          # new connections from one address
    lines = 8               # connections after `welcome`
    ping, dead, tick, send = 5, 15, 1, 5
    wake_every = 1


class Cut(Exception):
    """The connection ends without a word: too slow, too much, or not our language."""


def frame(message):
    content = json.dumps(message, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    return b"\x01" + len(content).to_bytes(4, "big") + content


class Line:
    """One connection, in one thread: it reads with a time limit and sends the pings in between."""

    def __init__(self, connection, limits):
        self.connection, self.limits = connection, limits
        self.buffer, self.left = bytearray(), limits.early_bytes   # left: None after `welcome`
        self.heard = time.monotonic()

    def send(self, message):
        self.connection.settimeout(self.limits.send)
        self.connection.sendall(frame(message))

    def _take(self):
        """The next whole message in the buffer, or None. A wrong header is refused before its content comes."""
        if len(self.buffer) < HEAD:
            return None
        length = int.from_bytes(self.buffer[1:HEAD], "big")
        if self.buffer[0] != 1 or length > MAX_JSON:
            raise Cut
        if len(self.buffer) < HEAD + length:
            return None
        content = bytes(self.buffer[HEAD:HEAD + length])
        del self.buffer[:HEAD + length]
        try:
            message = json.loads(content.decode("utf-8"))
        except (ValueError, RecursionError):
            raise Cut
        if not isinstance(message, dict) or not isinstance(message.get("t"), str):
            raise Cut
        return message

    def next(self, until):
        """The next message, or None when there is none by then. Pings are answered here."""
        while True:
            message = self._take()
            if message is None:
                left = until - time.monotonic()
                if left <= 0:
                    return None
                self.connection.settimeout(left)
                try:
                    data = self.connection.recv(16384 if self.left is None else self.left + 1)
                except socket.timeout:
                    return None
                if not data:
                    raise Cut
                self.heard = time.monotonic()
                self.buffer += data
                if self.left is not None:
                    self.left -= len(data)
                    if self.left < 0:
                        raise Cut
            elif message["t"] == "ping":
                n = message.get("n")
                self.send({"t": "pong", "n": n if type(n) is int and abs(n) < 2 ** 53 else 0})
            elif message["t"] != "pong":
                return message


class Server(socketserver.TCPServer):
    allow_reuse_address = True
    request_queue_size = 64

    def __init__(self, settings, folder, certificate, wake=wake, limits=Limits):
        self.name, self.folder, self.wake, self.limits = settings.name, folder, wake, limits
        self.devices, self.cards = Devices(folder), Cards(folder)
        self.devices.all(), self.cards.all()   # a broken file must stop the start, not every request
        path, self.fingerprint = certificate
        self.context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.context.minimum_version = ssl.TLSVersion.TLSv1_2
        self.context.load_cert_chain(path)
        self.lock = threading.Lock()   # for the next four
        self.early, self.recent, self.lines, self.last_wake = [], [], 0, float("-inf")
        self.stopping = threading.Event()
        bind = settings.bind.strip("[]")
        everywhere = bind in ("", "::")
        self.address_family = socket.AF_INET6 if everywhere or ":" in bind else socket.AF_INET
        try:
            super().__init__(("::" if everywhere else bind, settings.port), None)
        except OSError as error:
            if bind or error.errno == errno.EADDRINUSE:
                raise
            self.address_family = socket.AF_INET   # a computer without IPv6
            super().__init__(("0.0.0.0", settings.port), None)

    def server_bind(self):
        if self.address_family == socket.AF_INET6:
            self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        super().server_bind()

    def stop(self):
        """Says goodbye on every line and ends."""
        self.stopping.set()
        self.shutdown()
        self.server_close()
        end = time.monotonic() + 3
        while self.lines and time.monotonic() < end:
            time.sleep(0.05)

    # --- who may come in ---

    def process_request(self, request, client_address):
        home, now, limits = allowed(client_address[0]), time.monotonic(), self.limits
        place = str(plain(client_address[0])) if home else "strangers"
        with self.lock:
            self.recent = [(t, p) for t, p in self.recent if now - t < 1]
            if (sum(p == place for _, p in self.recent) >= limits.per_second or len(self.early) >= limits.early
                    or self.early.count(place) >= (limits.early_per_address if home else limits.strangers)):
                return request.close()
            self.recent.append((now, place))
            self.early.append(place)
        try:
            threading.Thread(target=self.serve_one, args=(request, place, home), daemon=True).start()
        except RuntimeError:   # no thread to be had
            self._known(place)
            request.close()

    def _known(self, place):
        with self.lock:
            self.early.remove(place)

    def serve_one(self, request, place, home):
        """In the thread of this connection, so that a slow handshake keeps nobody else waiting."""
        connection, until, device = request, time.monotonic() + self.limits.early_seconds, None
        try:
            request.settimeout(self.limits.early_seconds)
            connection = self.context.wrap_socket(request, server_side=True, do_handshake_on_connect=False)
            connection.do_handshake()   # the time limit is for all of it, also when it comes byte by byte
            line = Line(connection, self.limits)
            try:
                if not home:
                    raise Refused("not_home_network", "This waker only answers at home and over the VPN.")
                device = self.greet(line, until)
                if device:
                    self._known(place)
                    try:
                        self.talk(line, device)
                    finally:
                        with self.lock:
                            self.lines -= 1
            except Refused as error:
                line.send({"t": "error", "code": error.code, "message": error.message})
            except (Cut, OSError):
                raise
            except Exception as error:   # the text could hold something secret
                print("A request failed: %s" % type(error).__name__, flush=True)
                line.send({"t": "error", "code": "internal", "message": "The waker made a mistake. Try again."})
            self._finish(connection)
        except (Cut, OSError, ValueError):
            pass   # gone, too slow, or not speaking our language
        finally:
            connection.close()
            if not device:
                self._known(place)

    @staticmethod
    def _finish(connection):
        """Closing while the caller still sends would throw away our last words, so say goodbye and take in the rest
        for a moment."""
        connection.settimeout(1)
        try:
            connection.unwrap()
        except (OSError, ValueError):
            pass
        socket.socket.shutdown(connection, socket.SHUT_WR)
        end = time.monotonic() + 1
        while time.monotonic() < end and socket.socket.recv(connection, 65536):
            pass

    # --- the protocol ---

    def about(self):   # no network cards of its own: a waker is always on
        return {"host_name": self.name, "system": "waker", "mac": []}

    def greet(self, line, until):
        """The device after `welcome` (its place among the lines is taken then), None after `paired`."""
        while True:
            message = line.next(until)
            if message is None:
                raise Cut
            if message["t"] in ("pair", "hello"):
                break
        if type(message.get("v")) is not int or message["v"] != 1:
            raise Refused("internal", "This version of Novrin Remote is too old or too new for this waker.")
        if message["t"] == "pair":
            return line.send(self.pair(message))
        token = message.get("token")
        device = self.devices.find(token) if isinstance(token, str) else None
        if not device:
            raise Refused("unauthorized", "This device is not paired with this waker any more. Pair it again.")
        with self.lock:
            if self.lines >= self.limits.lines:
                raise Refused("busy", "Too many devices are connected. Try again in a moment.")
            self.lines += 1
        try:
            self.devices.saw(device["id"])
            line.send(dict(self.about(), t="welcome", rights=[], screens=[], state="open"))
        except BaseException:
            with self.lock:
                self.lines -= 1
            raise
        line.left = None
        return device

    def pair(self, message):
        name, kind, proof = (message.get(x) for x in ("name", "kind", "proof"))
        if not pairing.is_name(name) or kind not in KINDS or not isinstance(proof, str):
            raise Refused("internal", "This device did not tell a proper name.")
        mark = self.fingerprint
        code = pairing.use_code(self.folder, lambda c: pairing.same(pairing.viewer_proof(c, mark, name), proof), time.time())
        device_id, token = self.devices.add(name, kind)
        print("Paired with: %s" % ascii(name), flush=True)
        return dict(self.about(), t="paired", token=token, device_id=device_id, proof=pairing.host_proof(code, mark, token))

    def talk(self, line, device):
        limits, pinged, number = self.limits, time.monotonic(), 0
        while True:
            message = line.next(time.monotonic() + limits.tick)
            why = "off" if self.stopping.is_set() else None if self.devices.has(device["id"]) else "removed"
            if why:
                return line.send({"t": "bye", "why": why})
            now = time.monotonic()
            if now - line.heard >= limits.dead:
                raise Cut
            if now - pinged >= limits.ping:
                pinged, number = now, number + 1
                line.send({"t": "ping", "n": number})
            if message is None:
                continue
            if message["t"] == "bye":
                return
            action = {"wake": self.wake_one, "remember": self.remember}.get(message["t"])
            if action:   # everything else has no effect here
                try:
                    line.send({"t": action(message, device)})
                except Refused as error:   # the line stays open
                    line.send({"t": "error", "code": error.code, "message": error.message})

    def wake_one(self, message, device):
        mac = normalise_mac(message.get("mac"))
        name = self.cards.name_of(mac) if mac else None
        if name is None:
            raise Refused("unauthorized", "This waker does not know the computer that should wake up.")
        with self.lock:
            if time.monotonic() - self.last_wake < self.limits.wake_every:
                raise Refused("busy", "One at a time. Try again in a second.")
            self.last_wake = time.monotonic()
        if not self.wake(mac):
            print("The wake signal for %s could not be sent: no home network." % ascii(name), flush=True)
            raise Refused("internal", "The waker could not send the wake signal into any home network.")
        print("Sent the wake signal for %s, asked by %s." % (ascii(name), ascii(device["name"])), flush=True)
        return "woken"

    def remember(self, message, device):
        name, mac = message.get("name"), normalise_mac(message.get("mac"))
        if not mac or not pairing.is_name(name):
            raise Refused("internal", "This is not a name and the address of a network card.")
        try:
            self.cards.add(name, mac)
        except StateError as error:
            raise Refused("internal", str(error))
        print("Remembered %s, told by %s." % (ascii(name), ascii(device["name"])), flush=True)
        return "remembered"
