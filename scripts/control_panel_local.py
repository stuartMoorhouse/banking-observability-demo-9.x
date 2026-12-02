#!/usr/bin/env python3
"""Demo control panel (stdlib only), run from the project directory on your laptop.

Serves the page in scripts/control-panel/index.html at http://localhost:8091:
  - Controls: payments fault (scripts/trigger-incidents.sh over SSM) and load rate (scripts/generate-load.sh over SSM),
    with live payments p95, 5xx rate, fault state and active alerts read from the Observability project.
  - Demo steps: a fixed allowlist of project scripts, run as subprocesses with your own credentials
    (shared/infra.json, your AWS profile), with output streamed to the page.
  - Alert queue counter: open Security alerts against the one real incident, which falls as proposals are approved.
  - Links to both Kibana projects.
Nothing runs on host A for the panel and no credentials leave this machine.

Safety: binds 127.0.0.1 only; rejects requests whose Host header is not localhost (DNS rebinding); POSTs need the
X-Demo-Panel header; only the commands listed below can run, with no user-supplied arguments; one demo step at a time.

Usage: control_panel_local.py [--port 8091]
"""
import argparse
import base64
import collections
import datetime
import json
import os
import signal
import subprocess
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
STATIC = ROOT / "scripts" / "control-panel" / "index.html"
PY = "scripts/.venv/bin/python"

# id -> (label, description, argv, destructive)
STEPS = {
    "load-security-data": ("Load security data",
                           "Synthetic bank events: false-positive groups plus the WIN-PAY-04 to WIN-CARD-01 attack chain. Rules look back 30 to 60 minutes, so run this shortly before showing alerts.",
                           [PY, "-I", "scripts/generate_data.py", "--spread-minutes", "3", "--yes"], False),
    "attack": ("Run attack on host B", "Benign Elastic Defend detectable simulation on the Security host.",
               ["scripts/attack.sh"], False),
    "mark-fps": ("Mark false positives",
                 "Tags and closes the encoded PowerShell and backup job alerts as False Positive. These analyst decisions are what AlertZero's Rule Tuning Worker learns from.",
                 ["scripts/mark-false-positives.sh"], False),
    "check-tuning": ("Check AlertZero rule proposals",
                     "Lists what AlertZero has proposed and whether any proposal changes a rule. Run the Rule Tuning Worker in AlertZero first (Workflows, View, Managed, Run).",
                     ["scripts/check-alertzero-proposals.sh"], False),
    "validate": ("Check acceptance criteria", "Checks the whole demo against its acceptance criteria. Skips the Agent Builder call.",
                 ["scripts/validate.sh", "--skip-llm"], False),
    "attack-cleanup": ("Clean up the attack", "Removes the simulation artifacts from host B.",
                       ["scripts/attack.sh", "--cleanup"], False),
    "reset-demo": ("Reset the demo data", "Stops the fault, deletes the synthetic events and alerts, and regenerates the data.",
                   ["scripts/reset-demo.sh", "--yes", "--regenerate"], True),
}
# fault presets match scripts/trigger-incidents.sh
FAULTS = {"off": {"mode": "off", "latency_ms": 0, "error_rate": 0},
          "latency": {"mode": "latency", "latency_ms": 1500, "error_rate": 0},
          "errors": {"mode": "errors", "latency_ms": 0, "error_rate": 0.35}}
LOAD_STEPS = (0, 5, 10, 20, 40, 80)
CONTROL_TIMEOUT = 150

lock = threading.Lock()
control_lock = threading.Lock()            # fault and load changes go over SSM one at a time
remembered = {"fault": None, "fault_at": None, "load": None}   # last values set from this panel
job = {"id": None, "label": None, "started": None, "ended": None, "exit": None, "proc": None,
       "lines": collections.deque(maxlen=600), "total": 0}


def run_job(step_id):
    label, _, argv, _ = STEPS[step_id]
    env = dict(os.environ, PYTHONUNBUFFERED="1", TERM="dumb")
    try:
        proc = subprocess.Popen(argv, cwd=ROOT, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, bufsize=1, start_new_session=True)
    except OSError as exc:
        with lock:
            job.update(ended=time.time(), exit=-1, proc=None)
            job["lines"].append("could not start: %s" % exc)
        return
    with lock:
        job["proc"] = proc
    for line in proc.stdout:
        with lock:
            job["lines"].append(line.rstrip("\n"))
            job["total"] += 1
    code = proc.wait()
    with lock:
        job.update(ended=time.time(), exit=code, proc=None)


def start(step_id):
    with lock:
        if job["id"] and job["ended"] is None:
            return False
        job.update(id=step_id, label=STEPS[step_id][0], started=time.time(), ended=None, exit=None, proc=None, total=0)
        job["lines"].clear()
    threading.Thread(target=run_job, args=(step_id,), daemon=True).start()
    return True


def job_state():
    with lock:
        return {"id": job["id"], "label": job["label"], "started": job["started"], "ended": job["ended"],
                "exit": job["exit"], "running": bool(job["id"]) and job["ended"] is None,
                "lines": list(job["lines"]), "total": job["total"]}


def infra():
    try:
        return json.loads((ROOT / "shared" / "infra.json").read_text())
    except (OSError, ValueError):
        return {}


def es_request(path, body, project="observability"):
    obs = infra().get(project, {})
    url, user, pw = (obs.get("elasticsearch_url") or "").rstrip("/"), obs.get("username"), obs.get("password")
    if not (url and user and pw):
        return None
    req = urllib.request.Request(url + path, data=json.dumps(body).encode(), method="POST", headers={
        "Content-Type": "application/json",
        "Authorization": "Basic " + base64.b64encode(("%s:%s" % (user, pw)).encode()).decode()})
    try:
        with urllib.request.urlopen(req, timeout=8) as r:
            return json.loads(r.read())
    except (urllib.error.URLError, OSError, ValueError):
        return None


def traffic():
    """Payments requests, 5xx ratio and p95 latency over the last 5 minutes, from the application logs."""
    q = ("FROM logs.ecs.bank | WHERE service.name == \"payments\" AND @timestamp > NOW() - 5 minutes "
         "| STATS requests = COUNT(*), errors = COUNT(*) WHERE http.response.status_code >= 500, "
         "p95 = PERCENTILE(event.duration, 95)")
    d = es_request("/_query?format=json", {"query": q})
    try:
        n, errors, p95 = d["values"][0]
    except (TypeError, KeyError, IndexError):
        return None
    return {"requests": n or 0, "errors": errors or 0,
            "error_pct": round(100.0 * (errors or 0) / n, 1) if n else 0.0, "p95_ms": round((p95 or 0) / 1e6)}


def alerts():
    d = es_request("/.alerts-*/_search", {"size": 0, "query": {"term": {"kibana.alert.status": "active"}},
                                           "aggs": {"r": {"terms": {"field": "kibana.alert.rule.name", "size": 20}}}})
    try:
        return [{"rule": b["key"], "count": b["doc_count"]} for b in d["aggregations"]["r"]["buckets"]]
    except (TypeError, KeyError):
        return None


ATTACK_HOSTS = ["WIN-PAY-04", "WIN-CARD-01"]


def flood():
    """Security alert queue: total, open, closed, and open alerts on the attack-chain hosts (the one incident)."""
    d = es_request("/.alerts-security.alerts-default/_search", {"size": 0, "track_total_hits": True, "aggs": {
        "open": {"filter": {"term": {"kibana.alert.workflow_status": "open"}}, "aggs": {
            "attack": {"filter": {"terms": {"host.name": ATTACK_HOSTS}}}}},
        "closed": {"filter": {"term": {"kibana.alert.workflow_status": "closed"}}}}}, project="security")
    try:
        a = d["aggregations"]
        attack = a["open"]["attack"]["doc_count"]
        return {"total": d["hits"]["total"]["value"], "open": a["open"]["doc_count"], "closed": a["closed"]["doc_count"],
                "open_attack": attack, "open_noise": a["open"]["doc_count"] - attack,
                "incidents": 1 if attack else 0}
    except (TypeError, KeyError):
        return None


# How each kind of data reaches the Observability project: (label, how it travels, stream pattern, index fragment)
DATA_PATHS = (
    ("Prometheus metrics", "remote write", "metrics-bank.prometheus-*", "metrics-bank.prometheus"),
    ("OTel traces", "OTLP, EDOT Python", "traces-generic.otel-*", "traces-generic.otel"),
    ("OTel metrics", "OTLP, EDOT Python", "metrics-generic.otel-*", "metrics-generic.otel"),
    ("Application logs", "Filebeat", "logs.ecs.bank", "logs.ecs.bank"),
    ("Host metrics", "Elastic Agent", "metrics-system.cpu-*", "metrics-system.cpu"),
)


def data_paths():
    """Documents received in the last 10 minutes and the age of the newest one, for each way data reaches Elastic."""
    q = ("FROM " + ", ".join(p[2] for p in DATA_PATHS) + " METADATA _index | WHERE @timestamp > NOW() - 10 minutes "
         "| STATS docs = COUNT(*), newest = MAX(@timestamp) BY _index")
    d = es_request("/_query?format=json", {"query": q})
    if not d or "values" not in d:
        return None
    now = datetime.datetime.now(datetime.timezone.utc)
    found = {}
    for docs, newest, index in d["values"]:
        for label, _, _, frag in DATA_PATHS:
            if frag in index:
                try:
                    age = max(0, int((now - datetime.datetime.fromisoformat(newest.replace("Z", "+00:00"))).total_seconds()))
                except (TypeError, ValueError):
                    age = None
                prev = found.get(label)
                found[label] = {"docs": (prev["docs"] if prev else 0) + (docs or 0),
                                "age_s": age if not prev or prev["age_s"] is None else min(prev["age_s"], age or 0)}
    return [{"label": label, "route": route, "stream": stream, "docs": found.get(label, {}).get("docs", 0),
             "age_s": found.get(label, {}).get("age_s")} for label, route, stream, _ in DATA_PATHS]


def fault_state():
    """The Prometheus gauge bank_fault_active tells whether a fault is on; the mode comes from what this panel set."""
    d = es_request("/_query?format=json", {"query": (
        "FROM metrics-bank.prometheus-* | WHERE @timestamp > NOW() - 2 minutes AND labels.service == \"payments\" "
        "AND metrics.bank_fault_active IS NOT NULL | SORT @timestamp DESC | LIMIT 1 | KEEP metrics.bank_fault_active")})
    try:
        on = d["values"][0][0] >= 1
    except (TypeError, KeyError, IndexError):
        return None
    if not on:
        return dict(FAULTS["off"])
    mode = remembered["fault"]
    return dict(FAULTS[mode]) if mode in ("latency", "errors") else {"mode": "on", "latency_ms": None, "error_rate": None}


def run_control(argv):
    """Run a project script that talks to host A over SSM; returns (ok, last output lines)."""
    with control_lock:
        try:
            r = subprocess.run(argv, cwd=ROOT, env=dict(os.environ, TERM="dumb"), stdin=subprocess.DEVNULL,
                               capture_output=True, text=True, timeout=CONTROL_TIMEOUT)
        except (OSError, subprocess.TimeoutExpired) as exc:
            return False, str(exc)
    return r.returncode == 0, "\n".join((r.stdout + r.stderr).strip().splitlines()[-6:])


def kibana_links():
    cfg = infra()
    obs = {"Service inventory (traces)": "/app/apm/services", "Alerts": "/app/observability/alerts",
           "SLOs": "/app/slos", "Dashboards (search Bank)": "/app/dashboards#/list?title=Bank", "Discover": "/app/discover"}
    sec = {"Alerts": "/app/security/alerts", "Rules": "/app/security/rules",
           "Dashboards (search Bank)": "/app/dashboards#/list?title=Bank"}
    o, c = (cfg.get("observability", {}).get("kibana_url") or "").rstrip("/"), (cfg.get("security", {}).get("kibana_url") or "").rstrip("/")
    return ([{"label": k, "url": o + v} for k, v in obs.items()] if o else [],
            [{"label": k, "url": c + v} for k, v in sec.items()] if c else [])


class Handler(BaseHTTPRequestHandler):
    server_version = "demo-control-local"
    port = 8091

    def log_message(self, *args):
        pass

    def _send(self, code, body, ctype="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def _guard(self):
        host = (self.headers.get("Host") or "").lower()
        if host not in ("localhost:%d" % self.port, "127.0.0.1:%d" % self.port):
            self._send(403, {"error": "bad Host header"})
            return False
        if self.command == "POST" and self.headers.get("X-Demo-Panel") != "1":
            self._send(403, {"error": "missing X-Demo-Panel header"})
            return False
        return True

    def do_GET(self):
        if not self._guard():
            return
        path = self.path.split("?")[0]
        if path in ("/", "/index.html"):
            return self._send(200, STATIC.read_bytes(), "text/html; charset=utf-8")
        if path == "/healthz":
            return self._send(200, {"status": "ok", "mode": "local"})
        if path == "/api/status":
            with lock:
                since = {"mode": remembered["fault"], "at": remembered["fault_at"]}
            return self._send(200, {"now": int(time.time()), "fault": fault_state(), "load": (
                {"rps": remembered["load"]} if remembered["load"] is not None else None),
                "traffic": traffic(), "alerts": alerts(), "flood": flood(), "data_paths": data_paths(), "fault_changed_by_panel": since})
        if path == "/api/config":
            o, c = kibana_links()
            return self._send(200, {"observability": o, "security": c, "load_steps": list(LOAD_STEPS)})
        if path == "/api/steps":
            return self._send(200, {"steps": [{"id": k, "label": v[0], "description": v[1], "destructive": v[3]} for k, v in STEPS.items()],
                                    "job": job_state()})
        self._send(404, {"error": "not found"})

    def do_POST(self):
        if not self._guard():
            return
        path = self.path.split("?")[0]
        n = int(self.headers.get("Content-Length", "0") or 0)
        raw = self.rfile.read(n) if n else b"{}"
        if path == "/api/fault":
            try:
                mode = json.loads(raw).get("mode")
            except (ValueError, AttributeError):
                mode = None
            if mode not in FAULTS:
                return self._send(400, {"error": "mode must be one of off, latency, errors"})
            argv = ["scripts/trigger-incidents.sh", "stop"] if mode == "off" else ["scripts/trigger-incidents.sh", "start", mode]
            ok, out = run_control(argv)
            if not ok:
                return self._send(502, {"error": "fault change failed: " + out})
            with lock:
                remembered.update(fault=mode, fault_at=int(time.time()))
            return self._send(200, dict(FAULTS[mode]))
        if path == "/api/load":
            try:
                rps = int(json.loads(raw).get("rps"))
            except (ValueError, TypeError, AttributeError):
                rps = None
            if rps not in LOAD_STEPS:
                return self._send(400, {"error": "rps must be one of %s" % ", ".join(map(str, LOAD_STEPS))})
            ok, out = run_control(["scripts/generate-load.sh", "stop"] if rps == 0 else ["scripts/generate-load.sh", "rps", str(rps)])
            if not ok:
                return self._send(502, {"error": "load change failed: " + out})
            with lock:
                remembered["load"] = rps
            return self._send(200, {"rps": rps})
        if path.startswith("/api/steps/") and path.count("/") == 3:
            action = path.rsplit("/", 1)[1]
            if action == "stop":
                with lock:
                    proc = job["proc"]
                if proc and proc.poll() is None:
                    os.killpg(proc.pid, signal.SIGTERM)
                    return self._send(200, {"stopping": True})
                return self._send(409, {"error": "nothing is running"})
            if action in STEPS:
                if not start(action):
                    return self._send(409, {"error": "a step is already running"})
                return self._send(202, {"started": action})
        self._send(404, {"error": "not found"})


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=8091)
    a = ap.parse_args()
    if not STATIC.is_file():
        raise SystemExit("page not found: %s" % STATIC)
    Handler.port = a.port
    srv = ThreadingHTTPServer(("127.0.0.1", a.port), Handler)
    print("control panel: http://localhost:%d   (Ctrl-C to stop)" % a.port, flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        with lock:
            proc = job["proc"]
        if proc and proc.poll() is None:
            os.killpg(proc.pid, signal.SIGTERM)


if __name__ == "__main__":
    main()
