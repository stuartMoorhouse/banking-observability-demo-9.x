"""Steady mixed traffic generator. Env: RPS (default 20), TARGETS (name=url,...), MIX (name=weight,...), CONTROL_PORT.
Control (compose network only): GET /state, POST /rps {"rps": N} (0 pauses, max 200)."""
import json
import os
import random
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import requests

RPS = float(os.environ.get("RPS", "20"))
CONTROL_PORT = int(os.environ.get("CONTROL_PORT", "8089"))
MAX_RPS = 200.0
state = {"rps": RPS}
TARGETS = dict(kv.split("=", 1) for kv in os.environ.get(
    "TARGETS",
    "payments=http://payments:8081,accounts=http://accounts:8082,"
    "card-auth=http://card-auth:8083,fraud-check=http://fraud-check:8084").split(","))
MIX = dict((k, float(v)) for k, v in (kv.split("=") for kv in os.environ.get(
    "MIX", "payments=50,accounts=25,card-auth=15,fraud-check=10").split(",")))
PATHS = {
    "payments": ["/payments/transfer"],
    "accounts": ["/accounts/balance", "/accounts/transfer"],
    "card-auth": ["/card/authorize"],
    "fraud-check": ["/fraud/score"],
}
names = list(MIX)
weights = [MIX[n] for n in names]
session = requests.Session()
stats = {"sent": 0, "errors": 0}
lock = threading.Lock()


def one():
    name = random.choices(names, weights)[0]
    url = TARGETS[name] + random.choice(PATHS[name])
    try:
        r = session.post(url, json={"amount": round(random.uniform(1, 2000), 2)}, timeout=15)
        failed = r.status_code >= 500
    except requests.RequestException:
        failed = True
    with lock:
        stats["sent"] += 1
        stats["errors"] += int(failed)


class Control(BaseHTTPRequestHandler):
    def _send(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        with lock:
            self._send(200, {"rps": state["rps"], "sent": stats["sent"], "errors": stats["errors"]})

    def do_POST(self):
        try:
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0") or 0)) or b"{}")
            rps = float(body["rps"])
        except (ValueError, KeyError, TypeError):
            return self._send(400, {"error": "body must be {\"rps\": number}"})
        if not 0 <= rps <= MAX_RPS:
            return self._send(400, {"error": "rps must be between 0 and %d" % MAX_RPS})
        with lock:
            state["rps"] = rps
        self._send(200, {"rps": rps})

    def log_message(self, *args):
        pass


def main():
    threading.Thread(target=ThreadingHTTPServer(("0.0.0.0", CONTROL_PORT), Control).serve_forever, daemon=True).start()
    next_t = time.monotonic()
    last_report = time.monotonic()
    with ThreadPoolExecutor(max_workers=200) as pool:
        while True:
            with lock:
                rate = state["rps"]
            if rate <= 0:
                time.sleep(0.5)
                next_t = time.monotonic()
                continue
            pool.submit(one)
            next_t += 1.0 / rate
            time.sleep(max(0.0, next_t - time.monotonic()))
            if time.monotonic() - last_report > 60:
                with lock:
                    print("loadgen rps=%s sent=%d errors=%d" % (state["rps"], stats["sent"], stats["errors"]), flush=True)
                last_report = time.monotonic()


if __name__ == "__main__":
    main()
