"""Simulated banking microservice. One image, four containers (payments, accounts, card-auth, fraud-check).

Parameterised by env: SERVICE_NAME, PORT, DOWNSTREAMS (comma-separated URLs, payments only), LOG_DIR.
Fault control: POST /admin/fault {"mode":"off|latency|errors","latency_ms":N,"error_rate":0..1}
"""
import json
import logging
import os
import random
import sys
import threading
import time
import uuid
from datetime import datetime, timezone

import requests
from flask import Flask, Response, g, jsonify, request
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Gauge, Histogram, generate_latest

SERVICE = os.environ.get("SERVICE_NAME", "payments")
PORT = int(os.environ.get("PORT", "8081"))
LOG_DIR = os.environ.get("LOG_DIR", "/var/log/bank")
DOWNSTREAMS = [u for u in os.environ.get("DOWNSTREAMS", "").split(",") if u]
DOWNSTREAM_TIMEOUT = float(os.environ.get("DOWNSTREAM_TIMEOUT", "5"))

# route -> transaction type
ROUTES = {
    "payments": {"/payments/transfer": "payment"},
    "accounts": {"/accounts/balance": "balance", "/accounts/transfer": "internal_transfer"},
    "card-auth": {"/card/authorize": "card_authorisation"},
    "fraud-check": {"/fraud/score": "fraud_score"},
}[SERVICE]

BUCKETS = (0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0)

TRANSACTIONS = Counter("bank_transactions_total", "Banking transactions processed",
                       ["service", "type", "status"])
HTTP_REQUESTS = Counter("bank_http_requests_total", "HTTP requests by response code",
                        ["service", "route", "code"])
ERRORS = Counter("bank_errors_total", "Errors by kind", ["service", "route", "kind"])
DURATION = Histogram("bank_request_duration_seconds", "Request duration", ["service", "route"],
                     buckets=BUCKETS)
DOWNSTREAM_REQUESTS = Counter("bank_downstream_requests_total", "Calls to downstream services",
                              ["service", "target", "status"])
INFLIGHT = Gauge("bank_inflight_requests", "In-flight requests", ["service"])
QUEUE_DEPTH = Gauge("bank_queue_depth", "Simulated processing queue depth", ["service"])
FAULT_ACTIVE = Gauge("bank_fault_active", "1 when a fault mode other than off is set", ["service"])

FAULT = {"mode": "off", "latency_ms": 0, "error_rate": 0.0}
FAULT_LOCK = threading.Lock()

os.makedirs(LOG_DIR, exist_ok=True)


class JsonFormatter(logging.Formatter):
    def format(self, record):
        doc = {
            "@timestamp": datetime.now(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z"),
            "log.level": record.levelname.lower(),
            "service.name": SERVICE,
            "message": record.getMessage(),
        }
        doc.update(getattr(record, "fields", {}))
        return json.dumps(doc, separators=(",", ":"))


logger = logging.getLogger("bank")
logger.setLevel(logging.INFO)
logger.propagate = False
for h in (logging.FileHandler(os.path.join(LOG_DIR, SERVICE + ".log")), logging.StreamHandler(sys.stdout)):
    h.setFormatter(JsonFormatter())
    logger.addHandler(h)

app = Flask(__name__)
logging.getLogger("werkzeug").setLevel(logging.WARNING)
QUEUE_DEPTH.labels(SERVICE).set(0)
FAULT_ACTIVE.labels(SERVICE).set(0)


def _queue_depth_loop():
    depth = 0.0
    while True:
        with FAULT_LOCK:
            faulted = FAULT["mode"] == "latency"
        target = 5 + (FAULT["latency_ms"] / 20.0 if faulted else 0)
        depth += (target - depth) * 0.2 + random.uniform(-1, 1)
        QUEUE_DEPTH.labels(SERVICE).set(max(0, round(depth)))
        time.sleep(5)


threading.Thread(target=_queue_depth_loop, daemon=True).start()


@app.before_request
def _start():
    if request.path in ("/metrics", "/health"):
        return
    g.start = time.perf_counter()
    g.tx_id = request.headers.get("X-Transaction-Id") or uuid.uuid4().hex
    INFLIGHT.labels(SERVICE).inc()


def _finish(route, status, tx_type, error_message=None):
    elapsed = time.perf_counter() - g.start
    DURATION.labels(SERVICE, route).observe(elapsed)
    HTTP_REQUESTS.labels(SERVICE, route, str(status)).inc()
    TRANSACTIONS.labels(SERVICE, tx_type, "success" if status < 500 else "failed").inc()
    fields = {
        "http.request.method": request.method,
        "url.path": route,
        "http.response.status_code": status,
        "event.duration": int(elapsed * 1e9),
        "transaction.id": g.tx_id,
    }
    if status >= 500:
        fields["error.message"] = error_message or "internal error"
        ERRORS.labels(SERVICE, route, "http_5xx").inc()
        logger.error("%s %s -> %d" % (request.method, route, status), extra={"fields": fields})
    else:
        logger.info("%s %s -> %d" % (request.method, route, status), extra={"fields": fields})
    INFLIGHT.labels(SERVICE).dec()


def _handle(route, tx_type):
    with FAULT_LOCK:
        mode, lat, rate = FAULT["mode"], FAULT["latency_ms"], FAULT["error_rate"]
    time.sleep(max(0.0, random.lognormvariate(-3.6, 0.35)))  # baseline ~25 ms
    if mode == "latency":
        time.sleep(max(0.0, (lat + random.uniform(-0.1, 0.1) * lat) / 1000.0))
    if mode == "errors" and random.random() < rate:
        _finish(route, 500, tx_type, "simulated fault: upstream processor unavailable")
        return jsonify(error="processor unavailable", transaction_id=g.tx_id), 500

    # payments fans out to card-auth and fraud-check so a payments fault is visible downstream
    for url in DOWNSTREAMS:
        target = url.split("//")[1].split(":")[0]
        try:
            r = requests.post(url, json={"transaction_id": g.tx_id}, headers={"X-Transaction-Id": g.tx_id},
                              timeout=DOWNSTREAM_TIMEOUT)
            DOWNSTREAM_REQUESTS.labels(SERVICE, target, str(r.status_code)).inc()
            if r.status_code >= 500:
                _finish(route, 502, tx_type, "downstream %s returned %d" % (target, r.status_code))
                return jsonify(error="downstream failure", target=target), 502
        except requests.RequestException as exc:
            DOWNSTREAM_REQUESTS.labels(SERVICE, target, "error").inc()
            ERRORS.labels(SERVICE, route, "downstream_unreachable").inc()
            _finish(route, 503, tx_type, "downstream %s unreachable: %s" % (target, exc.__class__.__name__))
            return jsonify(error="downstream unreachable", target=target), 503

    _finish(route, 200, tx_type)
    return jsonify(status="ok", service=SERVICE, transaction_id=g.tx_id,
                   amount=round(random.uniform(5, 5000), 2), currency="GBP")


def _register(route, tx_type):
    def view():
        return _handle(route, tx_type)
    view.__name__ = "view_" + route.strip("/").replace("/", "_")
    app.add_url_rule(route, view_func=view, methods=["GET", "POST"])


for _route, _type in ROUTES.items():
    _register(_route, _type)


@app.route("/admin/fault", methods=["GET", "POST"])
def admin_fault():
    if request.method == "POST":
        body = request.get_json(silent=True) or {}
        mode = body.get("mode", "off")
        if mode not in ("off", "latency", "errors"):
            return jsonify(error="mode must be off, latency or errors"), 400
        with FAULT_LOCK:
            FAULT["mode"] = mode
            FAULT["latency_ms"] = int(body.get("latency_ms", 0)) if mode == "latency" else 0
            FAULT["error_rate"] = float(body.get("error_rate", 0)) if mode == "errors" else 0.0
            FAULT_ACTIVE.labels(SERVICE).set(0 if mode == "off" else 1)
            state = dict(FAULT)
        logger.warning("fault mode set to %s" % mode,
                       extra={"fields": {"labels.fault_mode": mode, "labels.latency_ms": state["latency_ms"],
                                         "labels.error_rate": state["error_rate"]}})
        return jsonify(state)
    with FAULT_LOCK:
        return jsonify(dict(FAULT))


@app.route("/health")
def health():
    return jsonify(status="ok", service=SERVICE)


@app.route("/metrics")
def metrics():
    return Response(generate_latest(), mimetype=CONTENT_TYPE_LATEST)


if __name__ == "__main__":
    logger.info("starting %s on port %d" % (SERVICE, PORT))
    app.run(host="0.0.0.0", port=PORT, threaded=True)
