"""Demo control panel for host A.

Runs in the compose network and is published on 127.0.0.1 only; reach it with scripts/open-control-panel.sh
(SSM port-forward). There is no login: access is whoever can open the SSM session.

Controls (all inside the compose network, no cloud credentials needed):
  POST /api/fault {"mode": "off|latency|errors"}   payments fault, same presets as scripts/trigger-incidents.sh
  POST /api/load  {"rps": N}                       load generator rate (0 pauses)
Status (GET /api/status) is read-only: fault and load state, plus read-only Elasticsearch queries against the
Observability project for the last 5 minutes of payments traffic and the active alerts.
Work that needs credentials which are not on this host (Security project data load, tuning, validate) stays in
scripts/ and is listed on the "Laptop steps" tab.

POSTs require the header X-Demo-Panel: 1, which a cross-site page cannot send to the forwarded port.
"""
import os
import threading
import time

import requests
from flask import Flask, jsonify, request

PORT = int(os.environ.get("PORT", "8090"))
FAULT_URL = os.environ.get("FAULT_URL", "http://payments:8081/admin/fault")
LOADGEN_URL = os.environ.get("LOADGEN_URL", "http://loadgen:8089")
ES_URL = os.environ.get("ES_URL", "").rstrip("/")
ES_AUTH = (os.environ.get("ES_USERNAME", ""), os.environ.get("ES_PASSWORD", ""))
KIBANA_URL = os.environ.get("KIBANA_URL", "").rstrip("/")
SEC_KIBANA_URL = os.environ.get("SEC_KIBANA_URL", "").rstrip("/")
TIMEOUT = 6

PRESETS = {
    "off": {"mode": "off", "latency_ms": 0, "error_rate": 0},
    "latency": {"mode": "latency", "latency_ms": 1500, "error_rate": 0},
    "errors": {"mode": "errors", "latency_ms": 0, "error_rate": 0.35},
}
LOAD_STEPS = (0, 5, 10, 20, 40, 80)

app = Flask(__name__, static_folder="static", static_url_path="")
_lock = threading.Lock()
_fault_since = {"mode": None, "at": None}   # when this panel last changed the fault (UTC epoch seconds)


@app.before_request
def require_header_on_post():
    if request.method == "POST" and request.headers.get("X-Demo-Panel") != "1":
        return jsonify(error="missing X-Demo-Panel header"), 403


def _get(url):
    try:
        r = requests.get(url, timeout=TIMEOUT)
        return r.json() if r.ok else None
    except (requests.RequestException, ValueError):
        return None


def _es(path, body):
    if not ES_URL:
        return None
    try:
        r = requests.post(ES_URL + path, json=body, auth=ES_AUTH, timeout=TIMEOUT)
        return r.json() if r.ok else None
    except (requests.RequestException, ValueError):
        return None


def traffic():
    """Payments requests, 5xx ratio and p95 latency over the last 5 minutes, from the application logs."""
    q = ("FROM logs.ecs.bank | WHERE service.name == \"payments\" AND @timestamp > NOW() - 5 minutes "
         "| STATS requests = COUNT(*), errors = COUNT(*) WHERE http.response.status_code >= 500, "
         "p95 = PERCENTILE(event.duration, 95)")
    d = _es("/_query?format=json", {"query": q})
    try:
        requests_, errors, p95 = d["values"][0]
    except (TypeError, KeyError, IndexError):
        return None
    return {"requests": requests_ or 0, "errors": errors or 0,
            "error_pct": round(100.0 * (errors or 0) / requests_, 1) if requests_ else 0.0,
            "p95_ms": round((p95 or 0) / 1e6)}


def alerts():
    """Active alerts per rule across all alert indices (Observability and stack)."""
    d = _es("/.alerts-*/_search", {"size": 0, "query": {"term": {"kibana.alert.status": "active"}},
                                    "aggs": {"r": {"terms": {"field": "kibana.alert.rule.name", "size": 20}}}})
    try:
        return [{"rule": b["key"], "count": b["doc_count"]} for b in d["aggregations"]["r"]["buckets"]]
    except (TypeError, KeyError):
        return None


@app.get("/api/status")
def status():
    fault = _get(FAULT_URL)
    load = _get(LOADGEN_URL + "/state")
    with _lock:
        since = dict(_fault_since)
    return jsonify(now=int(time.time()), fault=fault, load=load, traffic=traffic(), alerts=alerts(),
                   fault_changed_by_panel=since)


@app.get("/api/config")
def config():
    obs = {
        "Service inventory (traces)": "/app/apm/services",
        "Alerts": "/app/observability/alerts",
        "SLOs": "/app/slos",
        "Dashboards (search Bank)": "/app/dashboards#/list?title=Bank",
        "Discover": "/app/discover",
    }
    sec = {
        "Alerts": "/app/security/alerts",
        "Rules": "/app/security/rules",
        "Dashboards (search Bank)": "/app/dashboards#/list?title=Bank",
    }
    return jsonify(
        observability=[{"label": k, "url": KIBANA_URL + v} for k, v in obs.items()] if KIBANA_URL else [],
        security=[{"label": k, "url": SEC_KIBANA_URL + v} for k, v in sec.items()] if SEC_KIBANA_URL else [],
        presets=PRESETS, load_steps=LOAD_STEPS)


@app.post("/api/fault")
def set_fault():
    mode = (request.get_json(silent=True) or {}).get("mode")
    if mode not in PRESETS:
        return jsonify(error="mode must be one of off, latency, errors"), 400
    try:
        r = requests.post(FAULT_URL, json=PRESETS[mode], timeout=TIMEOUT)
        r.raise_for_status()
    except requests.RequestException as exc:
        return jsonify(error="payments service unreachable: %s" % exc), 502
    with _lock:
        _fault_since.update(mode=mode, at=int(time.time()))
    return jsonify(r.json())


@app.post("/api/load")
def set_load():
    try:
        rps = float((request.get_json(silent=True) or {})["rps"])
    except (KeyError, TypeError, ValueError):
        return jsonify(error="body must be {\"rps\": number}"), 400
    if not 0 <= rps <= 200:
        return jsonify(error="rps must be between 0 and 200"), 400
    try:
        r = requests.post(LOADGEN_URL + "/rps", json={"rps": rps}, timeout=TIMEOUT)
        r.raise_for_status()
    except requests.RequestException as exc:
        return jsonify(error="load generator unreachable: %s" % exc), 502
    return jsonify(r.json())


@app.get("/healthz")
def healthz():
    return jsonify(status="ok")


@app.get("/")
def index():
    return app.send_static_file("index.html")


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=PORT, threaded=True)
