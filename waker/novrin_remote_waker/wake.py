"""Networks, and the wake signal (magic packet) into the own ones."""

import ipaddress
import json
import re
import socket

from .programs import run

PORTS = (9, 7)
VPN = ipaddress.ip_network("100.64.0.0/10")
ALLOWED = [ipaddress.ip_network(x) for x in ("127.0.0.0/8", "::1/128", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16",
                                             "169.254.0.0/16", "fc00::/7", "fe80::/10")] + [VPN]


def plain(address):
    """One spelling for each caller: without the zone, and an IPv4 caller of an IPv6 socket as IPv4."""
    ip = ipaddress.ip_address(address.split("%")[0])
    return getattr(ip, "ipv4_mapped", None) or ip


def allowed(address):
    ip = plain(address)
    return any(ip in network for network in ALLOWED)


def normalise_mac(text):
    """aa:bb:cc:dd:ee:ff, or None. Dashes are accepted too."""
    mac = text.strip().lower().replace("-", ":") if isinstance(text, str) else ""
    good = re.fullmatch(r"[0-9a-f]{2}(:[0-9a-f]{2}){5}", mac) and mac not in ("00:00:00:00:00:00", "ff:ff:ff:ff:ff:ff")
    return mac if good else None


def magic_packet(mac):
    return b"\xff" * 6 + bytes.fromhex(mac.replace(":", "")) * 16


def networks(text=None):
    """[(own address, broadcast address)] of every private IPv4 network that knows broadcasts and has room for others.
    That leaves out loopback and VPNs, which carry no wake signal. `text`: the output of `ip -json addr`."""
    text = run(["ip", "-json", "addr"], 5) if text is None else text
    try:
        found = []
        for link in json.loads(text or "[]"):
            if {"UP", "BROADCAST"} <= set(link.get("flags", ())):
                for entry in link.get("addr_info", ()):
                    if entry.get("family") == "inet":
                        own = ipaddress.ip_interface("%s/%d" % (entry["local"], entry["prefixlen"]))
                        pair = (str(own.ip), str(own.network.broadcast_address))
                        if allowed(pair[0]) and own.ip not in VPN and own.network.prefixlen <= 30 and pair not in found:
                            found.append(pair)
        return found
    except (ValueError, KeyError, TypeError, AttributeError):
        return []


def send_udp(packet, address, broadcast, port):
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        s.bind((address, 0))   # so that it leaves through this network and no other
        s.sendto(packet, (broadcast, port))


def wake(mac, networks=networks, send=send_udp):
    """How many networks took the packet."""
    packet, taken = magic_packet(mac), set()
    for address, broadcast in networks():
        for port in PORTS:
            try:
                send(packet, address, broadcast, port)
                taken.add(broadcast)
            except OSError:
                pass
    return len(taken)
