import json
import os
import socket
import ssl
import sys
import tempfile
import threading
import time
import unittest

WAKER = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.dont_write_bytecode = True
sys.path.insert(0, WAKER)

from novrin_remote_waker import cli, config, pairing, server, store, wake  # noqa: E402,F401

with open(os.path.join(WAKER, "..", "fixtures", "protocol.json"), encoding="utf-8") as file:
    FIXTURE = json.load(file)
MAC = FIXTURE["magic_packet"]["mac"]
real_send = wake.send_udp


def never(*_):
    raise AssertionError("A test wanted to send into the real network.")


wake.send_udp = never
wake.wake.__defaults__ = (never, never)


class Fast(server.Limits):
    """Enough places for tests that are not about places."""
    early = early_per_address = lines = per_second = 100
    tick = 0.05


class Client:
    def __init__(self, port, hello=None):
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.check_hostname, context.verify_mode = False, ssl.CERT_NONE
        self.socket = context.wrap_socket(socket.create_connection(("127.0.0.1", port), 10))
        self.buffer = b""
        if hello:
            self.send(hello)

    def send(self, message):
        self.socket.sendall(server.frame(message))

    def read(self, pings=False):
        """The next message, or None when the other side closed."""
        try:
            while True:
                if len(self.buffer) >= 5:
                    end = 5 + int.from_bytes(self.buffer[1:5], "big")
                    if len(self.buffer) >= end:
                        content, self.buffer = self.buffer[5:end], self.buffer[end:]
                        message = json.loads(content.decode("utf-8"))
                        if message["t"] == "ping" and not pings:
                            continue
                        return message
                data = self.socket.recv(65536)
                if not data:
                    return None
                self.buffer += data
        except (ConnectionError, ssl.SSLError):
            return None

    def ask(self, message):
        self.send(message)
        return self.read()

    def close(self):
        self.socket.close()


class Case(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.folder = store.Folder(os.path.join(temporary.name, "state"))


class ServerCase(Case):
    """A real waker on a free port of 127.0.0.1 with one network that only writes down what it gets."""
    limits = Fast

    def setUp(self):
        super().setUp()
        self.certificate = store.certificate(self.folder)
        self.mark, self.sent, self.networks = self.certificate[1], [], [("192.168.1.5", "192.168.1.255")]
        self.start(self.limits)

    def start(self, limits):
        settings = config.Config({"name": "Test", "bind": "127.0.0.1"})
        settings.port = 0
        waker = server.Server(settings, self.folder, self.certificate, limits=limits, wake=lambda mac: wake.wake(
            mac, lambda: self.networks, lambda *all: self.sent.append(all)))
        threading.Thread(target=waker.serve_forever, args=(0.02,), daemon=True).start()
        self.addCleanup(waker.stop)
        self.server, self.port = waker, waker.server_address[1]
        self.devices, self.cards = waker.devices, waker.cards

    def client(self, hello=None):
        client = Client(self.port, hello)
        self.addCleanup(client.close)
        return client

    def new_code(self, age=0):
        return pairing.new_code(self.folder, time.time() - age)

    def attempt(self, code="0" * 10, name="My phone \u260e", **more):
        proof = pairing.viewer_proof(code, self.mark, str(name))
        return self.client().ask(dict({"t": "pair", "v": 1, "name": name, "kind": "android", "proof": proof}, **more))

    def token(self, name="My phone"):
        return self.attempt(self.new_code(), name)["token"]

    def hello(self, token):
        return self.client({"t": "hello", "v": 1, "token": token, "for": "wake"})

    def line(self, token=None):
        client = self.hello(token or self.token())
        self.assertEqual(client.read()["t"], "welcome")
        return client

    def refused(self, answer, code):
        self.assertEqual((answer["t"], answer["code"]), ("error", code))
        self.assertTrue(answer["message"])
