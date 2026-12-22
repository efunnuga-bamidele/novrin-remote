import contextlib
import io
import json
import os
import socket
import ssl
import struct
import subprocess
import sys
import threading
import time
from unittest import mock

from helpers import FIXTURE, MAC, WAKER, Case, Client, Fast, ServerCase, cli, config, pairing, real_send, server, store, wake


def link(name, address, bits, *flags, family="inet"):
    return {"ifname": name, "flags": list(flags), "addr_info": [{"family": family, "local": address, "prefixlen": bits}]}


class Small(Case):
    def test_fixture(self):
        f = FIXTURE
        self.assertEqual(pairing.normalise(f["typed_code"]), f["code"])
        self.assertEqual(pairing.viewer_proof(f["code"], f["fingerprint"], f["name"]), f["viewer_proof"])
        self.assertEqual(pairing.host_proof(f["code"], f["fingerprint"], f["token"]), f["host_proof"])
        self.assertEqual(pairing.link("10.66.0.2", 8687, f["fingerprint"], f["code"]), f["link"])
        self.assertEqual(server.frame({"t": "ping", "n": 1}).hex(), f["ping_frame"])
        self.assertEqual(wake.magic_packet(MAC).hex(), f["magic_packet"]["hex"])

    def test_names_and_macs(self):
        for name in ("a", "\u260e" * 60, "\U0001f44b" * 60):
            self.assertTrue(pairing.is_name(name))
        for name in ("", "  ", "a" * 61, "a\nb", "a\u202eb", "\ud800", None, 1):
            self.assertFalse(pairing.is_name(name))
        self.assertEqual(wake.normalise_mac(" AA-BB-CC-DD-EE-FF "), MAC)
        for mac in ("", "aabbccddeeff", MAC + ":00", "00:00:00:00:00:00", "ff:ff:ff:ff:ff:ff", None, ["a"], "\u0661" * 2 + MAC[2:]):
            self.assertIsNone(wake.normalise_mac(mac))

    def test_only_home(self):
        for address in ("127.0.0.1", "10.1.2.3", "172.31.0.1", "192.168.1.1", "169.254.1.1", "100.127.0.1", "::1",
                        "fd00::1", "fe80::1%en0", "::ffff:192.168.1.1"):
            self.assertTrue(wake.allowed(address), address)
        for address in ("8.8.8.8", "172.32.0.1", "100.128.0.1", "2001:db8::1", "::ffff:8.8.8.8", "0.0.0.0"):
            self.assertFalse(wake.allowed(address), address)
        self.assertEqual(str(wake.plain("::ffff:10.0.0.1")), "10.0.0.1")

    def test_networks(self):
        up = ("BROADCAST", "MULTICAST", "UP", "LOWER_UP")
        text = json.dumps([link("lo", "127.0.0.1", 8, "LOOPBACK", "UP"), link("eth0", "192.168.1.5", 24, *up),
                           link("eth1", "10.0.5.1", 22, *up), link("eth2", "203.0.113.5", 24, *up),
                           link("eth3", "192.168.9.1", 24, "BROADCAST"), link("eth4", "fd00::1", 64, *up, family="inet6"),
                           link("wg0", "10.66.0.1", 24, "POINTOPOINT", "NOARP", "UP"), link("ts0", "100.64.0.9", 24, *up),
                           link("one", "192.168.7.7", 32, *up), {}])
        self.assertEqual(wake.networks(text), [("192.168.1.5", "192.168.1.255"), ("10.0.5.1", "10.0.7.255")])
        for broken in ("", "no", "[1]", "{}", '[{"flags":["UP","BROADCAST"],"addr_info":[{"family":"inet"}]}]'):
            self.assertEqual(wake.networks(broken), [])

    def test_what_is_sent(self):
        sent, nets = [], [("192.168.1.5", "192.168.1.255"), ("10.0.0.1", "10.0.0.255")]
        self.assertEqual(wake.wake(MAC, lambda: nets, lambda *all: sent.append(all)), 2)
        packet = bytes.fromhex(FIXTURE["magic_packet"]["hex"])
        self.assertEqual(sent, [(packet, a, b, port) for a, b in nets for port in (9, 7)])
        self.assertEqual(wake.wake(MAC, lambda: nets, mock.Mock(side_effect=OSError)), 0)
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as listener:   # the real sender, but to ourselves only
            listener.bind(("127.0.0.1", 0))
            listener.settimeout(5)
            real_send(packet, "127.0.0.1", "127.0.0.1", listener.getsockname()[1])
            self.assertEqual(listener.recv(1000), packet)

    def test_settings(self):
        self.assertEqual(config.Config({"port": 8688, "name": "Cellar"}).port, 8688)
        for data in ([], {"port": 0}, {"port": True}, {"port": 65536}, {"name": ""}, {"bind": 1}, {"prot": 1}):
            with self.assertRaises(config.ConfigError):
                config.Config(data)


class Pairing(ServerCase):
    def test_right_reused_expired_missing(self):
        self.refused(self.attempt(), "code_expired")
        code = self.new_code()
        answer = self.attempt(code)
        self.assertEqual({k: answer[k] for k in ("t", "host_name", "system", "mac")},
                         {"t": "paired", "host_name": "Test", "system": "waker", "mac": []})
        self.assertRegex(answer["token"], r"^[A-Za-z0-9_-]{43}$")
        self.assertEqual(answer["proof"], pairing.host_proof(code, self.mark, answer["token"]))
        self.assertEqual([(d["id"], d["name"], d["kind"]) for d in self.devices.all()],
                         [(answer["device_id"], "My phone \u260e", "android")])
        self.refused(self.attempt(code), "code_expired")
        self.refused(self.attempt(self.new_code(age=601)), "code_expired")

    def test_five_wrong_tries_in_parallel(self):
        code, answers = self.new_code(), []
        threads = [threading.Thread(target=lambda: answers.append(self.attempt()["code"])) for _ in range(20)]
        [t.start() for t in threads]
        [t.join() for t in threads]
        self.assertEqual(sorted(answers), ["too_many_tries"] * 15 + ["wrong_code"] * 5)
        self.refused(self.attempt(code), "too_many_tries")
        self.assertEqual(self.devices.all(), [])
        self.assertEqual(self.attempt(self.new_code())["t"], "paired")

    def test_one_code_lets_one_in(self):
        code, answers = self.new_code(), []
        threads = [threading.Thread(target=lambda: answers.append(self.attempt(code)["t"])) for _ in range(10)]
        [t.start() for t in threads]
        [t.join() for t in threads]
        self.assertEqual(sorted(answers), ["error"] * 9 + ["paired"])

    def test_odd_questions_cost_no_try(self):
        code = self.new_code()
        for more in ({"name": "a\u202eb"}, {"name": 5}, {"kind": "toaster"}, {"kind": []}, {"proof": None}, {"v": 2}, {"v": True}):
            self.refused(self.attempt(code, **more), "internal")
        self.assertEqual(self.attempt(code)["t"], "paired")

    def test_no_secret_is_kept_or_printed(self):
        printed = io.StringIO()
        with contextlib.redirect_stdout(printed), contextlib.redirect_stderr(printed):
            code, token = self.new_code(), None
            token = self.attempt(code)["token"]
            self.cards.add("PC", MAC)
            self.assertEqual(self.line(token).ask({"t": "wake", "mac": MAC})["t"], "woken")
            self.hello("wrong" + token).read()
        kept = b""
        for name in os.listdir(self.folder.path):
            self.assertEqual(os.stat(self.folder.file(name)).st_mode & 0o77, 0)
            with open(self.folder.file(name), "rb") as file:
                kept += file.read()
        self.assertIn("Sent the wake signal for 'PC'", printed.getvalue())
        for secret in (token, code):
            self.assertNotIn(secret.encode(), kept)
            self.assertNotIn(secret, printed.getvalue())


class Session(ServerCase):
    def test_welcome_and_unknown_tokens(self):
        token = self.token()
        self.assertEqual(self.hello(token).read(), {"t": "welcome", "host_name": "Test", "system": "waker", "rights": [],
                                                    "screens": [], "mac": [], "state": "open"})
        for wrong in ("", "x", token[:-1] + ("A" if token[-1] != "A" else "B"), None, 5, "\ud800"):
            client = self.client()
            client.socket.sendall(b"\x01" + struct.pack(">I", len(json.dumps({"t": "hello", "v": 1, "token": wrong})))
                                  + json.dumps({"t": "hello", "v": 1, "token": wrong}).encode())
            self.refused(client.read(), "unauthorized")
            self.assertIsNone(client.read())

    def test_nothing_before_hello(self):
        self.cards.add("PC", MAC)
        client = self.client()
        client.send({"t": "wake", "mac": MAC})
        client.send({"t": "remember", "name": "X", "mac": "02:00:00:00:00:01"})
        self.assertEqual(client.ask({"t": "ping", "n": 3}), {"t": "pong", "n": 3})
        self.assertEqual((self.sent, len(self.cards.all())), ([], 1))

    def test_wake(self):
        line = self.line()
        self.refused(line.ask({"t": "wake", "mac": MAC}), "unauthorized")
        self.assertEqual(self.sent, [])
        self.assertEqual(line.ask({"t": "remember", "name": "PC", "mac": MAC.upper()}), {"t": "remembered"})
        self.assertEqual(line.ask({"t": "wake", "mac": MAC}), {"t": "woken"})
        packet = bytes.fromhex(FIXTURE["magic_packet"]["hex"])
        self.assertEqual(self.sent, [(packet, "192.168.1.5", "192.168.1.255", port) for port in (9, 7)])
        self.refused(line.ask({"t": "wake", "mac": "02:00:00:00:00:01"}), "unauthorized")
        for mac in (None, "x", [MAC]):
            self.refused(line.ask({"t": "wake", "mac": mac}), "unauthorized")
        self.assertEqual(len(self.sent), 2)

    def test_one_wake_a_second_for_all_together(self):
        self.cards.add("PC", MAC)
        one, two = self.line(), self.line()
        self.assertEqual(one.ask({"t": "wake", "mac": MAC})["t"], "woken")
        self.refused(one.ask({"t": "wake", "mac": MAC}), "busy")
        self.refused(two.ask({"t": "wake", "mac": MAC}), "busy")
        self.assertEqual(len(self.sent), 2)
        time.sleep(1.05)
        self.assertEqual(two.ask({"t": "wake", "mac": MAC})["t"], "woken")

    def test_no_network(self):
        self.cards.add("PC", MAC)
        self.networks = []
        self.refused(self.line().ask({"t": "wake", "mac": MAC}), "internal")

    def test_remember_at_most_32(self):
        line = self.line()
        for n in range(32):
            self.assertEqual(line.ask({"t": "remember", "name": "PC %d" % n, "mac": "02:00:00:00:00:%02x" % n})["t"], "remembered")
        self.refused(line.ask({"t": "remember", "name": "More", "mac": MAC}), "internal")
        self.assertEqual(line.ask({"t": "remember", "name": "New name", "mac": "02:00:00:00:00:00"})["t"], "remembered")
        self.assertEqual((len(self.cards.all()), self.cards.name_of("02:00:00:00:00:00")), (32, "New name"))
        for name, mac in (("", MAC), ("a\nb", MAC), ("PC", "x"), (None, None)):
            self.refused(line.ask({"t": "remember", "name": name, "mac": mac}), "internal")

    def test_everything_else_does_nothing(self):
        line = self.line()
        for message in ({"t": "view", "screen": "1"}, {"t": "text", "text": "x"}, {"t": "action", "action": "sleep"}, {"t": "?"}):
            line.send(message)
        self.assertEqual(line.ask({"t": "ping", "n": 2 ** 70}), {"t": "pong", "n": 0})
        self.assertIsNone(line.ask({"t": "bye", "why": "disconnected"}))

    def test_unpaired_devices_go_at_once(self):
        line = self.line()
        other = store.Devices(self.folder)   # what `unpair` does in another process
        self.assertTrue(other.remove(other.all()[0]["id"]))
        self.assertEqual(line.read(), {"t": "bye", "why": "removed"})
        self.assertIsNone(line.read())

    def test_stop_says_goodbye(self):
        line = self.line()
        threading.Thread(target=self.server.stop).start()
        self.assertEqual(line.read(), {"t": "bye", "why": "off"})

    def test_pings_and_silence(self):
        class Quick(Fast):
            ping, dead = 0.2, 0.7
        token = self.token()
        self.start(Quick)
        line, begun = self.line(token), time.monotonic()
        self.assertEqual([line.read(pings=True) for _ in range(2)], [{"t": "ping", "n": 1}, {"t": "ping", "n": 2}])
        self.assertIsNone(line.read())
        self.assertLess(time.monotonic() - begun, 3)


class Strangers(ServerCase):
    def ended(self, data, client=None):
        """The waker closes without a word after this."""
        client = client or self.client()
        with contextlib.suppress(OSError):
            client.socket.sendall(data)
        self.assertIsNone(client.read())

    def test_garbage(self):
        whole = lambda content: b"\x01" + struct.pack(">I", len(content)) + content
        for data in (b"GET / HTTP/1.1\r\n\r\n", b"\x00" * 5, bytes.fromhex(FIXTURE["picture_frame"]["hex"]), whole(b""), whole(b"{"),
                     whole(b"[]"), whole(b"5"), whole(b"\xff"), whole(b"{}"), whole(b'{"t":1}'), whole(b"[" * 3000)):
            self.ended(data)
        with socket.create_connection(("127.0.0.1", self.port), 5) as plain:   # no TLS at all
            plain.sendall(b"hello" * 10)
            with contextlib.suppress(ConnectionError):
                while plain.recv(1000):
                    pass
        self.assertEqual(self.attempt(self.new_code())["t"], "paired")

    def test_too_much(self):
        self.ended(b"\x01" + struct.pack(">I", 65537))
        self.ended(server.frame({"t": "ping", "n": 1, "x": "y" * 4096}))    # more than 4 KB before `welcome`
        self.ended(server.frame({"t": "?", "x": "y" * 60}) * 60)
        token = self.token()
        line = self.line(token)
        line.send({"t": "?", "x": "y" * 60000})
        self.assertEqual(line.ask({"t": "ping", "n": 1})["t"], "pong")
        self.ended(b"\x01" + struct.pack(">I", 65537), line)
        self.ended(b"\x02" + struct.pack(">I", 10), self.line(token))

    def test_from_outside(self):
        token = self.token()
        with mock.patch.object(server, "allowed", lambda address: False):
            client = self.hello(token)
            self.refused(client.read(), "not_home_network")
            self.assertIsNone(client.read())

    def test_slow_callers_block_nobody_and_are_ended(self):
        class Impatient(Fast):
            early_seconds, early_per_address, early = 1.5, 20, 40
        token = self.token()
        self.start(Impatient)
        silent = [socket.create_connection(("127.0.0.1", self.port)) for _ in range(10)] + [self.client().socket]
        dripping, begun = self.client(), time.monotonic()
        dripping.socket.send(b"\x01\x00\x00\x0f\x00")   # a message whose content comes one byte at a time
        self.line(token).close()
        self.assertLess(time.monotonic() - begun, 1)
        with self.assertRaises(OSError):
            while time.monotonic() - begun < 6:
                dripping.socket.send(b" ")
                time.sleep(0.1)
        self.assertLess(time.monotonic() - begun, 4)
        for s in silent:
            s.settimeout(3)
            self.assertEqual(s.recv(10), b"")
            s.close()
        self.assertEqual(self.server.early, [])

    def turned_away(self, client):
        client.settimeout(0.3)
        try:
            return client.recv(1) == b""
        except socket.timeout:
            return False
        except ConnectionError:
            return True

    def test_places(self):
        class Tight(Fast):
            early_per_address, early = 4, 6
        self.start(Tight)
        with mock.patch.object(server, "plain", side_effect="AAAAABBBC"):
            many = [socket.create_connection(("127.0.0.1", self.port)) for _ in range(9)]
            self.assertEqual([self.turned_away(s) for s in many], [False] * 4 + [True] + [False] * 2 + [True] * 2)
            [s.close() for s in many]

    def test_four_a_second(self):
        class Paced(Fast):
            per_second = 4
        self.start(Paced)
        many = [socket.create_connection(("127.0.0.1", self.port)) for _ in range(6)]
        self.assertEqual([self.turned_away(s) for s in many], [False] * 4 + [True] * 2)
        [s.close() for s in many]
        time.sleep(1)
        self.assertEqual(self.client().ask({"t": "ping", "n": 1})["t"], "pong")

    def test_at_most_so_many_lines(self):
        class Two(Fast):
            lines = 2
        token = self.token()
        self.start(Two)
        first, _ = self.line(token), self.line(token)
        self.refused(self.hello(token).read(), "busy")
        self.assertIsNone(first.ask({"t": "bye"}))
        time.sleep(0.1)
        self.line(token)

    def test_the_real_limits(self):
        real = server.Limits
        self.assertEqual((real.early_seconds, real.early_bytes, real.early, real.per_second, real.lines, real.ping, real.dead,
                          real.wake_every), (10, 4096, 8, 4, 8, 5, 15, 1))


class Command(Case):
    """The real command in a process of its own, with a state folder and settings of its own."""

    def setUp(self):
        super().setUp()
        with socket.create_server(("127.0.0.1", 0)) as s:
            self.port = s.getsockname()[1]
        self.settings = self.folder.file("settings.json")
        with open(self.settings, "w") as file:
            json.dump({"name": "Cellar", "bind": "127.0.0.1", "port": self.port}, file)
        self.env = dict(os.environ, STATE_DIRECTORY=self.folder.path, PATH="/usr/bin:/bin")

    def start(self, *args):
        return subprocess.Popen([sys.executable, os.path.join(WAKER, "novrin-remote-waker"), "--config", self.settings] + list(args),
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True, env=self.env)

    def do(self, *args):
        child = self.start(*args)
        out, errors = child.communicate(timeout=30)
        return child.returncode, out, errors

    def test_computers(self):
        self.assertIn("No computer", self.do("list")[1])
        self.assertEqual(self.do("add", "Office PC", "AA-BB-CC-DD-EE-FF")[0], 0)
        self.assertEqual(self.do("list")[1], MAC + "  Office PC\n")
        for args in (("add", "PC", "x"), ("add", "a\nb", MAC), ("remove", "nothing"), ("unpair", "nobody")):
            code, _, errors = self.do(*args)
            self.assertEqual((code, errors.count("\n")), (1, 1), errors)
        self.assertEqual(self.do("remove", "Office PC")[0], 0)
        self.assertIn("No computer", self.do("list")[1])

    def test_run_pair_devices_unpair_stop(self):
        self.assertIn("does not seem to be running", self.do("pair", "--host", "127.0.0.1")[1])
        running = self.start("run")
        self.addCleanup(lambda: (running.kill(), running.communicate()))
        self.assertIn("answers on port %d" % self.port, running.stdout.readline())
        code, out, errors = self.do("pair", "--host", "127.0.0.1")
        self.assertEqual((code, errors), (0, ""))
        self.assertNotIn("does not", out)
        words = dict(x.split(":", 1) for x in out.splitlines() if ":  " in x)
        code, mark = pairing.normalise(words["Code"]), words["Fingerprint"].strip()
        self.assertEqual(words["Link"].strip(), pairing.link("127.0.0.1", self.port, mark, code))
        answer = Client(self.port, {"t": "pair", "v": 1, "name": "Tablet", "kind": "android",
                                    "proof": pairing.viewer_proof(code, mark, "Tablet")}).read()
        self.assertEqual(answer["host_name"], "Cellar")
        self.assertIn(answer["device_id"] + "  Tablet (android)", self.do("devices")[1])
        self.assertIn("running", self.do("check")[1])
        self.assertEqual(self.do("unpair", answer["device_id"])[0], 0)
        refused = Client(self.port, {"t": "hello", "v": 1, "token": answer["token"]}).read()
        self.assertEqual(refused["code"], "unauthorized")
        running.terminate()
        self.assertEqual(running.wait(10), 0)

    def test_port_taken(self):
        with socket.create_server(("127.0.0.1", self.port)):
            code, _, errors = self.do("run")
        self.assertEqual(code, 1)
        self.assertIn("Port %d is already used by another program" % self.port, errors)
        self.assertNotIn("Traceback", errors)
