"""The commands of novrin-remote-waker."""

import argparse
import errno
import hashlib
import os
import signal
import socket
import ssl
import sys
import threading
import time

from . import __version__, config, pairing, programs, store, wake
from .server import Server


def folder():
    return store.Folder(store.default_folder())


def taken(port):
    return ("Port %d is already used by another program. When this computer runs the Novrin Remote app too, that is the "
            "one. Give the waker a port of its own: write {\"port\": %d} into %s and start the waker again."
            % (port, port + 1 if port < 65535 else port - 1, config.PATH))


def answering(settings, fingerprint):
    """Who answers on our port: True the waker, False another program, None nobody."""
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.check_hostname, context.verify_mode = False, ssl.CERT_NONE   # the fingerprint tells
    host = settings.bind.strip("[]")
    try:
        plain = socket.create_connection(("127.0.0.1" if host in ("", "::", "0.0.0.0") else host, settings.port), 2)
    except OSError:
        return None
    try:
        with plain, context.wrap_socket(plain) as connection:
            return hashlib.sha256(connection.getpeercert(True)).hexdigest() == fingerprint
    except (OSError, ValueError):
        return False


def run(settings, args):
    place = folder()
    certificate = store.certificate(place)
    try:
        server = Server(settings, place, certificate, wake=wake.wake)
    except OSError as error:
        raise store.StateError(taken(settings.port) if error.errno == errno.EADDRINUSE else
                               "Port %d cannot be used: %s." % (settings.port, error.strerror))
    stopped = threading.Thread(target=server.stop)   # must not run in the thread that serves

    def stop(*_):
        if stopped.ident is None:
            stopped.start()

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    print("Novrin Remote waker %s answers on port %d. Fingerprint of the certificate: %s"
          % (__version__, server.server_address[1], certificate[1]), flush=True)
    server.serve_forever()
    stopped.join()


def own_address():
    """The address this computer uses at home. Connecting a UDP socket sends nothing."""
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        try:
            s.connect(("192.0.2.1", 9))
            return s.getsockname()[0]
        except OSError:
            return None


def pair(settings, args):
    place = folder()
    fingerprint = store.certificate(place)[1]
    host = args.host or own_address()
    if not host:
        raise store.StateError("The address of this computer was not found. Give it: pair --host 192.168.1.10")
    code = pairing.new_code(place, time.time())
    link = pairing.link(host, settings.port, fingerprint, code)
    print("Code:         %s-%s\nAddress:      %s   Port: %d\nFingerprint:  %s\nLink:         %s\n"
          % (code[:5], code[5:], host.strip("[]"), settings.port, fingerprint, link))
    picture = programs.run(["qrencode", "-t", "ansiutf8"], 10, text_in=link)   # not as an argument: others see those
    if picture:
        print(picture)
    print("The code works once, for the next 10 minutes. Over the VPN, use the address the waker has there (--host).")
    who = answering(settings, fingerprint)
    if who is None:
        print("The waker does not seem to be running. Start it before you use the code.")
    elif not who:
        print("But the waker does not answer. " + taken(settings.port))


def add(settings, args):
    mac = wake.normalise_mac(args.mac)
    if not mac:
        raise store.StateError("%s is not the address of a network card. It looks like aa:bb:cc:dd:ee:ff." % ascii(args.mac))
    if not pairing.is_name(args.name):
        raise store.StateError("The name must have 1 to 60 characters.")
    store.Cards(folder()).add(args.name, mac)
    print("Your paired devices can wake %s (%s) through this waker now." % (args.name, mac))


def list_(settings, args):
    found = store.Cards(folder()).all()
    for c in found:
        print("%s  %s" % (c["mac"], c["name"]))
    if not found:
        print("No computer is known yet. Start with: novrin-remote-waker add NAME MAC")


def remove(settings, args):
    if not store.Cards(folder()).remove(args.computer, wake.normalise_mac(args.computer)):
        raise store.StateError("There is no such computer. See: novrin-remote-waker list")
    print("Removed. This waker does not wake it any more.")


def devices(settings, args):
    found = store.Devices(folder()).all()
    for d in found:
        print("%s  %s (%s)  last seen %s" % (d["id"], d["name"], d["kind"],
                                             time.strftime("%Y-%m-%d %H:%M", time.localtime(d["last_seen"]))))
    if not found:
        print("No device is paired yet. Start with: novrin-remote-waker pair")


def unpair(settings, args):
    if not store.Devices(folder()).remove(args.id):
        raise store.StateError("There is no device with this id. See: novrin-remote-waker devices")
    print("Unpaired. This device has no access any more.")


def check(settings, args):
    """Looks at everything waking needs, and sends nothing."""
    place = folder()
    fingerprint = store.certificate(place)[1]
    who, networks = answering(settings, fingerprint), wake.networks()
    print("Name:         %s\nPort:         %d\nFingerprint:  %s\nWaker:        %s\nDevices:      %d paired\nComputers:    %d of %d"
          % (settings.name, settings.port, fingerprint, {True: "running", False: "not reached", None: "not running"}[who],
             len(store.Devices(place).all()), len(store.Cards(place).all()), store.MAX_CARDS))
    for address, broadcast in networks:
        print("Network:      %s, wake signals go to %s" % (address, broadcast))
    if who is False:
        raise store.StateError(taken(settings.port))
    if not networks:
        raise store.StateError("No home network was found, so nothing can be woken. (The program ip has to be there.)")


def main(argv=None):
    parser = argparse.ArgumentParser(prog="novrin-remote-waker", description="Wakes your computers at home when one of "
                                     "your own paired devices asks for it.")
    parser.add_argument("--version", action="version", version="novrin-remote-waker " + __version__)
    parser.add_argument("--config", metavar="FILE", help="settings file (default: %s)" % config.PATH)
    commands = parser.add_subparsers(dest="command", metavar="COMMAND", required=True)

    def command(name, do, words, *arguments):
        one = commands.add_parser(name, help=words)
        one.set_defaults(do=do)
        for argument, about in arguments:
            one.add_argument(argument, help=about)

    command("run", run, "start the waker")
    command("pair", pair, "make a code that lets one device in",
            ("--host", "address or name for the link, for example the VPN address"))
    command("add", add, "let paired devices wake a computer", ("name", "what you call it"),
            ("mac", "address of its network card, like aa:bb:cc:dd:ee:ff"))
    command("list", list_, "list the computers that can be woken")
    command("remove", remove, "do not wake a computer any more", ("computer", "its name or network card address"))
    command("devices", devices, "list the paired devices")
    command("unpair", unpair, "take the access away from one device", ("id", "from the list of devices"))
    command("check", check, "look whether everything is ready; sends nothing")
    args = parser.parse_args(argv)
    os.umask(0o077)
    try:
        args.do(config.load(args.config), args)
    except (config.ConfigError, store.StateError) as error:
        print(error, file=sys.stderr)
        return 1
    except PermissionError as error:
        print("Not allowed: %s. Try it with sudo." % error.filename, file=sys.stderr)
        return 1
    return 0
