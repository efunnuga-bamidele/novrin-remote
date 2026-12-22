"""The waker on 127.0.0.1 that sends nothing. Prints a link for the next device every time one was used, and every packet it would send. Ends with its input."""
import os, sys, tempfile, threading, time
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "waker"))
from novrin_remote_waker import config, pairing, server, store, wake  # noqa: E402

with tempfile.TemporaryDirectory() as temporary:
    folder = store.Folder(os.path.join(temporary, "state"))
    certificate = store.certificate(folder)
    settings = config.Config({"name": "Little box", "bind": "127.0.0.1"})
    settings.port = 0
    waker = server.Server(settings, folder, certificate, wake=lambda mac: wake.wake(
        mac, lambda: [("192.168.1.5", "192.168.1.255")], lambda *what: print("would send", mac, flush=True)))
    threading.Thread(target=waker.serve_forever, daemon=True).start()

    def links():
        known = -1
        while True:
            now = len(waker.devices.all())
            if now != known:
                known = now
                print("link", pairing.link("127.0.0.1", waker.server_address[1], certificate[1], pairing.new_code(folder, time.time())), flush=True)
            time.sleep(0.1)
    threading.Thread(target=links, daemon=True).start()
    sys.stdin.read()
    print("knows", [str(card) for card in waker.cards.all()], flush=True)
    waker.stop()
