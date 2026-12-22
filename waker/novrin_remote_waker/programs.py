"""Running other programs so that they cannot hang or crash the waker (as in Novrin Home)."""

import os
import selectors
import shutil
import signal
import subprocess
import time

MAX_OUTPUT = 1024 * 1024


def run(args, timeout=10, text_in=None):
    """The output of a program, or None when it is missing, fails, hangs or prints far too much.

    `args` is always a fixed list and never goes through a shell. The program gets its own process group,
    so that helpers it started are stopped with it and cannot keep the pipe open."""
    program = shutil.which(args[0])
    if not program:
        return None
    try:
        child = subprocess.Popen([program] + args[1:], stdin=subprocess.PIPE if text_in else subprocess.DEVNULL,
                                 stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, start_new_session=True,
                                 env=dict(os.environ, LC_ALL="C"))
    except OSError:
        return None
    deadline = time.monotonic() + timeout
    parts, size, finished = [], 0, False
    try:
        if text_in:
            child.stdin.write(text_in.encode())   # short texts only: they fit in the pipe
            child.stdin.close()
        with selectors.DefaultSelector() as selector:
            selector.register(child.stdout, selectors.EVENT_READ)
            while size <= MAX_OUTPUT and selector.select(max(0, deadline - time.monotonic())):
                data = os.read(child.stdout.fileno(), 65536)
                if not data:
                    finished = True
                    break
                parts.append(data)
                size += len(data)
        if finished and child.wait(max(0.1, deadline - time.monotonic())) == 0:
            return b"".join(parts).decode("utf-8", "replace")
    except (OSError, subprocess.TimeoutExpired):
        pass
    finally:
        if child.poll() is None:
            try:
                os.killpg(child.pid, signal.SIGKILL)
            except OSError:
                pass
            child.wait()
        child.stdout.close()
    return None
