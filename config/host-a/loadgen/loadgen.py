"""Steady mixed traffic generator. Env: RPS (default 20), TARGETS (name=url,...), MIX (name=weight,...)."""
import os
import random
import threading
import time
from concurrent.futures import ThreadPoolExecutor

import requests

RPS = float(os.environ.get("RPS", "20"))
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


def main():
    interval = 1.0 / RPS
    next_t = time.monotonic()
    last_report = time.monotonic()
    with ThreadPoolExecutor(max_workers=max(8, int(RPS * 2))) as pool:
        while True:
            pool.submit(one)
            next_t += interval
            time.sleep(max(0.0, next_t - time.monotonic()))
            if time.monotonic() - last_report > 60:
                with lock:
                    print("loadgen rps=%s sent=%d errors=%d" % (RPS, stats["sent"], stats["errors"]), flush=True)
                last_report = time.monotonic()


if __name__ == "__main__":
    main()
