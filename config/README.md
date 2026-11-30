# Solution configuration files

Inputs for the configure scripts and for the Host A bundle. No file here calls a live service. JSON files may contain underscore-prefixed keys (documentation only, including `_unverified`); strip them before sending with `jq 'walk(if type=="object" then with_entries(select(.key|startswith("_")|not)) else . end)'`.

Target: Elastic Cloud Serverless, Observability Complete project and Security project.

## Host A bundle (`host-a/`), shipped by Terraform to `/opt/bank`

| File | Purpose | Status |
|---|---|---|
| docker-compose.yml | prometheus, node-exporter, payments, accounts, card-auth, fraud-check, loadgen | Local, not tested |
| prometheus.yml.tmpl | scrape config plus remote_write to Elastic; placeholders `${ES_REMOTE_WRITE_URL}`, `${ES_USERNAME}`, `${ES_PASSWORD}` | Remote write fields confirmed in docs |
| bank_services/ (app.py, Dockerfile, requirements.txt) | one Flask image, four containers | Compiles; not run |
| loadgen/ | ~20 rps mixed traffic (env `RPS`) | Compiles; not run |

Render with `envsubst '$ES_REMOTE_WRITE_URL $ES_USERNAME $ES_PASSWORD' < prometheus.yml.tmpl > prometheus.yml` (values from `/opt/bank/.env`), create `/var/log/bank` (mode 0755), then `docker compose up -d --build`.

### Contracts

- Remote write: Terraform supplies the direct Elasticsearch endpoint `https://<es>/_prometheus/metrics/bank/default/api/v1/write` (path routing sets dataset and namespace) with basic auth as the project admin user, because the ec provider cannot create an API key. The docs recommend the Managed Prometheus Remote Write endpoint on Serverless (`event:write` for `apm`, label routing only; https://www.elastic.co/docs/reference/managed-inputs/prometheus-remote-write), but its URL is shown only in the Elastic Cloud console. Switch to it by changing `ES_REMOTE_WRITE_URL`, adding `write_relabel_configs` for `data_stream_dataset`/`data_stream_namespace`, and using `authorization: {type: ApiKey, credentials: ...}`.
- Metrics data stream: `metrics-bank.prometheus-default` (TSDS).
- Logs data stream: `logs.ecs.bank`.
- Log path contract: each service writes one JSON object per line to `/var/log/bank/<service>.log` on the host (`payments.log`, `accounts.log`, `card-auth.log`, `fraud-check.log`), bind-mounted from the containers. The Fleet-managed Elastic Agent on the host reads `/var/log/bank/*.log` via the filestream package policy. Fields: `@timestamp`, `log.level`, `service.name`, `message`, `http.request.method`, `url.path`, `http.response.status_code`, `event.duration` (nanoseconds), `transaction.id`, and on failures `error.message`.
- Fault control (loopback only on the host): `POST http://127.0.0.1:<port>/admin/fault` with JSON `{"mode":"off|latency|errors","latency_ms":N,"error_rate":0..1}`; `GET` returns current state. Ports: payments 8081, accounts 8082, card-auth 8083, fraud-check 8084. Default `off`. Examples: latency `{"mode":"latency","latency_ms":800}`, errors `{"mode":"errors","error_rate":0.3}`, clear `{"mode":"off"}`. Setting a fault also writes a warning log line and sets gauge `bank_fault_active`. Prometheus UI is on 127.0.0.1:9090.
- Service endpoints (loadgen targets): payments `POST /payments/transfer` (calls card-auth `/card/authorize` and fraud-check `/fraud/score`, returns 502/503 if a downstream fails), accounts `/accounts/balance` and `/accounts/transfer`, card-auth `/card/authorize`, fraud-check `/fraud/score`; all services expose `/metrics` and `/health`.
- Metrics exposed: `bank_transactions_total{service,type,status}`, `bank_http_requests_total{service,route,code}`, `bank_errors_total{service,route,kind}`, `bank_request_duration_seconds{service,route}` (buckets 5 ms to 10 s), `bank_downstream_requests_total`, gauges `bank_inflight_requests`, `bank_queue_depth`, `bank_fault_active`; node_exporter `node_*`.

## Observability project (`observability/`)

Placeholders: `__KIBANA_URL__`, `__POLICY_ID__` (agent policy of Host A), `__FILESTREAM_VERSION__`, `__SYSTEM_VERSION__`, `__WORKFLOW_ID__` (id returned by the workflow create call, or `payments-remediation` if created with that id), `__WEBHOOK_CONNECTOR_ID__` (`bank-remediation-webhook`), `__WORKFLOW_ACTION_CONNECTOR_ID__`.

| File | Endpoint | Status |
|---|---|---|
| fleet-packages.json | POST /api/fleet/epm/packages/{name}; POST /api/fleet/package_policies | package_policies path confirmed; EPM path and filestream inner payload unverified |
| promql-queries.json / .md | ES\|QL `PROMQL` command; GET /_prometheus/{index}/api/v1/query_range | PROMQL syntax and HTTP API confirmed in docs; metric/label names unverified against live data; TS fallbacks unverified |
| dashboard.json | POST /api/dashboards | endpoint confirmed; PROMQL inside panels and `breakdown_by` unverified |
| alert-rule.json | POST /api/alerting/rule/{id} (Classic Alerting, `.es-query`) | path confirmed; ES\|QL params and workflow action unverified. Rule uses the logs ES\|QL query; PROMQL rule variant is marked unverified |
| connector-webhook.json | POST /api/actions/connector/{id} | path and fields confirmed in API reference; `.webhook` config values unverified at runtime |
| workflow-payments-remediation.yaml | POST /api/workflows/workflow `{id, yaml}` | endpoint and step types (`elasticsearch.esql.query`, `cases.createCase`, `cases.addComment`, `http`) confirmed; ES\|QL step output shape follows the examples repo. Alert trigger needs the rule action attached |
| agent-builder/tools/*.json | POST /api/agent_builder/tools | esql tool schema confirmed. Alerts tool field access unverified. Workflow tool (`run_payments_remediation`) type/config unverified (UI documented) |
| agent-builder/agent.json | POST /api/agent_builder/agents | schema confirmed; platform.core.execute_esql / generate_esql tool ids unverified (search, list_indices, get_index_mapping, get_document_by_id confirmed by example) |
| nightshift.md | UI only | No API documented; no nightshift.json |

Key facts and caveats:

- The `PROMQL` ES|QL command is GA on Serverless: https://www.elastic.co/docs/reference/query-languages/esql/commands/promql . Agent Builder tools and the alert rule use the logs-based ES|QL query as the primary form because parameter substitution inside PROMQL options and PROMQL inside the rule executor are not documented; the PROMQL form is stored as `_promql_alternative` in each tool.
- Alerting-to-workflow: an `alert` trigger does nothing until the workflow is added to the rule under Actions > Workflows (https://www.elastic.co/docs/explore-analyze/workflows/triggers/alert-triggers). The API form of that action is unverified; if rejected, attach it in the UI. The webhook action works without the workflow.
- Docs also describe Universal Alerting (ES|QL rules with action policies); not used here.
- Cases in a workflow use `cases.*` steps (the `kibana.createCaseDefaultSpace` alias is deprecated in 9.4).
- Filestream ingests only files of at least 1024 bytes.

## Security project (`security/`)

Adapted from alert-zero-demo for a bank. Placeholders unchanged: `__AGENT_POLICY_ID__`, `__POLICY_NAME__`, `__PACKAGE_VERSION__`, `__KQL_AS_LUCENE__`, `__ALERT_IDS__`, `__SCANNER_IP__` (198.51.100.77).

| File | Endpoint | Status |
|---|---|---|
| advanced-settings.json | POST /api/kibana/settings | keys confirmed (as alert-zero-demo); endpoint unverified on Serverless |
| fleet-packages.json | POST /api/fleet/epm/packages/{name} | endpoint unverified |
| defend-package-policy.json | POST /api/fleet/package_policies | path confirmed; inner payload unverified |
| prebuilt-rules.json | PUT /api/detection_engine/rules/prepackaged, then _bulk_action enable | install endpoint confirmed; some names medium confidence |
| false-positive-actions.json | signals/search, signals/tags, signals/status | endpoints confirmed; KQL re-themed to scenarios.md |
| threat-report.md / .json | none (reference only) | fictional, TLP:CLEAR, RFC 5737 IPs, hosts WIN-PAY-04 and WIN-CARD-01 |
| scenarios.md | none | generator contract (hosts, users, processes, counts, timing, rules) |

AlertZero caveats are unchanged from alert-zero-demo: custom threat reports cannot be supplied, the Alert analysis workflow connector id must exist on the project, and the advanced-settings endpoint may need the internal path.
