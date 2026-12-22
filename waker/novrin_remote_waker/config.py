"""The settings file. Everything in it is optional, and so is the file."""

import json
import socket

from .pairing import is_name

PATH = "/etc/novrin-remote-waker/config.json"
PORT = 8687


class ConfigError(Exception):
    pass


class Config:
    def __init__(self, data=None):
        data = {} if data is None else data
        if not isinstance(data, dict):
            raise ConfigError("The settings must stand in { }.")
        unknown = set(data) - {"name", "port", "bind"}
        if unknown:
            raise ConfigError("These settings are not known: %s." % ", ".join(sorted(unknown)))
        self.name = data.get("name", socket.gethostname().split(".")[0][:60] or "Waker")
        if not is_name(self.name):
            raise ConfigError('"name" must be a text of 1 to 60 characters.')
        self.port = data.get("port", PORT)
        if type(self.port) is not int or not 1 <= self.port <= 65535:
            raise ConfigError('"port" must be a number from 1 to 65535.')
        self.bind = data.get("bind", "")   # empty: every address of this computer, IPv4 and IPv6
        if not isinstance(self.bind, str):
            raise ConfigError('"bind" must be an address in quotes.')


def load(path=None):
    try:
        with open(path or PATH, encoding="utf-8") as file:
            return Config(json.load(file))
    except FileNotFoundError:
        if path:
            raise ConfigError("There is no settings file %s." % path)
        return Config()
    except OSError as error:
        raise ConfigError("The settings file %s cannot be read: %s." % (path or PATH, error.strerror))
    except (ValueError, RecursionError) as error:
        raise ConfigError("The settings file %s is not valid JSON: %s." % (path or PATH, error))
    except ConfigError as error:
        raise ConfigError("In the settings file %s: %s" % (path or PATH, error))
