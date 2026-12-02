# Banking Observability Demo Runbook

Step-by-step guide to deploy, run, present and tear down the demo. It covers Prometheus metrics queried with the PromQL command in ES|QL, an alert that runs a Workflow and opens a Case, Agent Builder, NightShift (Observability project), and AlertZero (Security project).

NightShift and AlertZero are Preview features and several API paths used by the scripts were written from documentation. Where a step cannot be automated, the script prints the manual UI step. Reference: https://www.elastic.co/docs/reference/query-languages/esql/commands/promql

## 1. What gets built

| Part | What it is |
|---|---|
| Observability Serverless project (Complete tier) | Receives Prometheus remote write, service logs, host metrics. Hosts the dashboard, alert rule, Workflow, Agent Builder agent, NightShift |
| Security Serverless project | Receives synthetic events and Elastic Defend telemetry. Hosts the rules, alerts and AlertZero |
| Host A (EC2) | Four banking services (payments, accounts, card-auth, fraud-check) instrumented with EDOT Python for traces, node_exporter, Prometheus, load generator, Elastic Agent for logs |
| Host B (EC2) | Ubuntu with Elastic Agent and Elastic Defend |

Timeline: allow about 20 minutes to deploy, 10 minutes to configure, and up to 2.5 hours before NightShift shows a detection. Start the fault early (step 6).

## 2. Prerequisites and environment checks

Tools: `terraform` 1.5 or later, `jq`, `curl`, `python3`, AWS CLI v2.

```bash
export EC_API_KEY=<your Elastic Cloud API key>
export AWS_PROFILE=company
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN   # these override the profile

code=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: ApiKey $EC_API_KEY" https://api.elastic-cloud.com/api/v1/deployments)
echo "$code"                                                       # must be 200
aws sts get-caller-identity --query Account --output text          # must print 461485115270
```

If the key check is not 200, stop and create a new key in the Elastic Cloud console (Organization > API keys). The same key must still be valid when you destroy (step 11), otherwise destroy fails and the projects keep billing.

Cost: two Serverless projects, two small EC2 hosts, and LLM usage by NightShift, Agent Builder and AlertZero Workers all bill while they exist. Tear down when finished.

## 3. Deploy the infrastructure

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars     # set the required tags and your values
terraform init
terraform plan
terraform apply
cd ..
```

Terraform creates both projects, the agent policies, the two hosts, and writes `shared/infra.json` (mode 0600, holds credentials; never share it). Check without printing secrets:

```bash
jq '{region, obs: .observability.kibana_url, sec: .security.kibana_url, host_a: .host_a.instance_id, host_b: .host_b.instance_id}' shared/infra.json
```

If apply times out waiting on a project, wait five minutes, run `terraform plan` and check that no second project was created before applying again. Do not re-run apply repeatedly on the same failure.

## 4. Configure both projects

```bash
scripts/configure.sh
```

This runs `configure-observability.sh` then `configure-security.sh`:

- Observability: installs the system, filestream and elastic_agent packages, adds the host and app-log integrations to the Observability agent policy, creates the webhook connector, the Workflow, the alerting rule, the Agent Builder tools and agent, and the dashboard. It then probes the PROMQL command and records the result in `results/promql-mode.txt`.
- Security: applies the AlertZero advanced settings, installs the Fleet packages, adds Elastic Defend to the Security agent policy, installs and enables the prebuilt rules.

Read the MANUAL STEPS block each script prints. Typical items: attaching the Workflow to the rule (Alerts > Manage rules > Actions > Workflows), importing the dashboard if the Dashboards API rejects it, and the two onboarding steps below.

Query form: if `results/promql-mode.txt` says `PROMQL` the dashboards and the talk-track use the PROMQL command. If it says `TS-fallback`, use the `fallback_*` queries in `config/observability/promql-queries.json` and tell the audience the PromQL view is the same data. `PROMQL-unconfirmed` means the command parsed but no data had arrived yet; re-check in step 6.

## 4.1 Deploy the custom detection rules and dashboards

```bash
scripts/deploy-custom-rules.sh      # four custom rules on the Security project (idempotent)
scripts/deploy-dashboards.sh        # Bank SOC Overview (Security) and Bank Payments Service Health (Observability)
```

- Rules live in `config/security/custom-rules/` as one JSON file per rule: an EQL sequence (Word macro PowerShell followed by an LSASS dump), an ES|QL aggregation (the same unsigned binary on two or more hosts), a threshold rule (10 or more encoded PowerShell executions by one account) and a custom query (remote service creation with `sc.exe`). Each carries MITRE ATT&CK mappings and the tag `Bank Demo`. `deploy-custom-rules.sh --only 01` deploys a single rule.
- The rules look back 30 to 60 minutes and run every 5 minutes, so they only alert on fresh data. Run `generate_data.py` (step 6) within 30 minutes of presenting. The first alerts appear 5 to 10 minutes after the data is indexed.
- The tuning exceptions in `config/security/exceptions.json` are not applied by this step. They are part of the demo (section 7.9).
- Both dashboard scripts update an existing dashboard with the same title instead of creating a duplicate.

```bash
scripts/deploy-obs-alerts.sh        # Observability alerts and SLO (idempotent)
```

- Creates a data view for `logs.ecs.bank` and three Observability-native alerts from `config/observability/alerts/`: "Bank - 5xx errors by service" (custom threshold, grouped by service), "Bank - Payments p95 latency above 500 ms" (custom threshold), and the "Payments availability" SLO (99%, rolling 7 days) with a burn-rate rule. Alerts land in `.alerts-observability.threshold` and `.alerts-observability.slo`, not in `.alerts-stack` where the original "Payments latency or error ratio breach" rule writes.
- The latency rule only fires under the latency fault (`trigger-incidents.sh start latency`). The errors fault triggers the other two. The latency rule has not been fired in testing.
- The SLO burn-rate rule needs a few minutes of SLO data after creation before it can alert.

## 4.2 Tracing (EDOT Python)

The four services run under `opentelemetry-instrument` (EDOT Python) and send traces to the Managed OTLP endpoint of the Observability project (`endpoints.ingest`), landing in `traces-generic.otel-default`. Terraform creates the API key (`terraform/elastic_otlp.tf`, `apm` application `event:write` only) and writes the endpoint and key to `host-a.env` in the S3 bucket. A fresh `terraform apply` therefore deploys tracing from boot.

To push a change in `config/host-a` or the environment file to a running host without recreating it:

```bash
cd terraform && terraform apply      # updates only the S3 objects
cd .. && scripts/refresh-host-a.sh   # pulls them onto host A and rebuilds the containers
scripts/trigger-incidents.sh start errors   # the restart resets the in-memory fault
```

If the alert "Payments latency or error ratio breach" was already active, it stays one continuous alert across the restart, so criterion 4 in `validate.sh` (which counts alerts that started after the fault) can report no alert. Stop the fault, wait for the alert to recover, then start it again for a clean measurement.

## 4.3 Control panel

A web page for running the demo without a terminal. It runs on your laptop, nothing is added to host A, and no port is open to the internet.

```bash
scripts/control-panel-local.sh      # then open http://localhost:8091
```

- Controls: payments fault (off, latency, errors) and load rate (pause, 5, 10, 20, 40, 80 rps), plus live payments p95, 5xx rate, fault state and active alerts. Fault and load changes run `trigger-incidents.sh` and `generate-load.sh` over SSM, so each takes a few seconds; because they use the scripts, `shared/env.json` gets the fault start time and `validate.sh` criterion 4 measures it. Status is read from the Observability project in Elasticsearch.
- Demo steps: Load security data, Run attack on host B, Show tuning, Reset tuning, Check acceptance criteria, Clean up the attack, Reset the demo data. Each is a Run button; output streams into the page. One step runs at a time and Stop ends it. Reset the demo data asks for confirmation.
- Scenario, Architecture and Links tabs for the Observability and Security projects.
- The fault tile follows the Prometheus gauge `bank_fault_active`, so it shows a fault set outside the panel as a plain "On" (without the mode). The load tile shows the last rate set from the panel and says "Not set" until you pick one.
- It uses your own credentials: the project credentials in `shared/infra.json` and your AWS profile. It binds to `127.0.0.1`, rejects other Host headers and POSTs without the `X-Demo-Panel` header, and can only run the fixed commands in `scripts/control_panel_local.py`.

## 5. Manual onboarding (no API)

Observability Kibana, NightShift (Complete tier, default space only):
1. Open NightShift, connect the Local Elasticsearch connector to this project.
2. Turn detection on for the service logs (`logs.ecs.bank`). Slack is not needed.
3. Detection warms up for 40 minutes to 2.5 hours.

Security Kibana, AlertZero:
1. Open AlertZero in the Security navigation. Keep all six Workers on and autonomy on Manual. Keep the Elastic Managed LLM models.
2. The Alert analysis workflow is enabled by the advanced settings. If AlertZero says Alert Triage needs it, re-run `scripts/configure-security.sh`.

Kibana logins: username and password are in `shared/infra.json` under `observability` and `security`. Do not print them on a shared screen.

## 6. Run the demo data and the fault

```bash
scripts/run-demo.sh --yes
```

The script waits for both agents to be Healthy, starts the load generator, starts the payments fault, creates the Python environment (with `pip-audit`), indexes the synthetic security data, runs the attack on host B, waits for at least 60 alerts, and marks the admin-script and backup-job alerts as false positives for Rule Tuning. Logs are written to `results/`.

Starting the fault now matters: NightShift needs the error logs to exist long enough to warm up. The fault runs until you stop it (`scripts/trigger-incidents.sh stop`). For a clean metrics story, stop it and restart it 10 minutes before presenting.

Useful controls:

```bash
scripts/generate-load.sh rps 40            # change traffic
scripts/trigger-incidents.sh start errors  # switch to an error-rate fault
scripts/trigger-incidents.sh stop
scripts/wait-for-alerts.sh --threshold 60
scripts/validate.sh                        # PASS/FAIL/MANUAL for all 12 criteria, writes results/validation.json
```

The demo is ready when `validate.sh` reports no FAIL, the alert count is at least 60, and the MANUAL items below are confirmed. Criteria 7 and 10 depend on LLM output; re-run a Worker or wait for NightShift if they are thin.

## 6.1 Pre-flight (30 to 60 minutes before)

1. Run the environment checks in step 2.
2. `scripts/validate.sh`. Fix any FAIL.
3. In Observability Kibana confirm: dashboard shows data, the rule has fired, the Case exists, the Workflow execution is green, NightShift has a detection.
4. In Security Kibana run each AlertZero Worker on demand and check Proposed actions. Proposed actions expire after 72 hours.
5. Do not approve anything yet; approvals are part of the demo.
6. Detection engineering: confirm `scripts/tune-rules.sh --revert` has been run (the rules must be untuned at the start), that the four `Bank Demo` rules show alerts in Security > Alerts, and that the "Bank SOC Overview" dashboard shows data. If the last data load was more than 30 minutes ago, run `generate_data.py` again and wait for the rules to run.
7. Payments dashboard: the 5xx rate and the warnings panels are empty until the fault runs. Start it (`scripts/trigger-incidents.sh start errors`) before opening "Bank Payments Service Health".
8. Observability alerts and traces: in Observability > Alerts the "Bank" rules show alerts (5xx and SLO burn rate under the errors fault), and Applications > Service inventory lists payments, accounts, card-auth and fraud-check. `validate.sh` criterion 13 checks both.

## 7. Presenter talk-track

About 30 minutes. Keep the Observability dashboard, Discover and Alerts in tabs, and Security > AlertZero in another window.

### 7.1 Prometheus metrics and PromQL (5 min)

Open Discover in ES|QL mode on `metrics-*.prometheus-*`. Prometheus on the payments platform scrapes four services and node_exporter and ships the samples to Elastic with remote write, so the team keeps the Prometheus tooling it already runs. Run the p99 query from `config/observability/promql-queries.md`, for example the payments p99 latency, and show the line chart. The PROMQL command is the same PromQL the engineers already write, and the result is a normal ES|QL table, so it can be piped on: filter it, join it with a lookup, or chart it. Point out that no range selector is needed; the window follows the time picker.

### 7.2 Dashboard (3 min)

Open the "Bank Prometheus Overview" dashboard. Walk through payments p99 latency, error ratio, request rate by service, and host CPU. Each panel is a PromQL query, so changing the time range rescales the step automatically. With the load generator running, the baseline p99 is around 100 ms.

### 7.3 The incident (3 min)

Start or point to the fault (`scripts/trigger-incidents.sh start latency`). On the dashboard payments p99 climbs and, with the error fault, the error ratio follows. Only payments is affected by the injected fault, and the other services stay healthy, which is visible in the by-service panels.

### 7.4 Alert, Workflow, Case (5 min)

Open Alerts: the rule "Payments latency or error ratio breach" fires within five minutes of the fault. Open Workflows > Executions: the Workflow ran on that alert, pulled the recent payments health with ES|QL, opened a Case with that context, and called the webhook. Open the Case to show the evidence already attached, so the on-call engineer starts with the facts. The webhook is a stub; in a real bank it pages the on-call tool or opens an ITSM ticket.

### 7.5 Agent Builder (4 min)

Open Agent Builder and chat with the Bank Ops Assistant: "why is payments slow?" The agent calls its tools over the Prometheus metrics, alerts and Cases, finds the payments latency and error spike, and cites the numbers. Ask a follow-up such as "which downstream service is affected?" or ask it to run the remediation Workflow. Point out that the agent answers from the same data the dashboard uses and every tool call is visible.

### 7.6 NightShift (4 min)

Open NightShift in the Observability project. It has been watching the service logs since the fault started and, after its warm-up, lists the payments fault as a detection with a completed investigation and proposed actions. Walk through what it found and how it reasoned from the error logs. Because detection takes 40 minutes to 2.5 hours, it only shows a result if the fault ran long enough; if it is empty, say so and use the Agent Builder answer instead.

### 7.7 AlertZero Workers (6 min)

Switch to the Security project. In Security > Alerts there are hundreds of open alerts and no way to read them all. Open AlertZero > Proposed actions:
- Alert Triage: open a close proposal for a false-positive group (vulnerability scanner or developer installers) and show the evidence. Approve it.
- Attack Discovery: show the attack on WIN-PAY-04 and WIN-CARD-01 for user jdoe: Outlook to Word to encoded PowerShell, credential access against LSASS, lateral movement to the card system.
- Endpoint Analysis: for the real attack on host B, show the evidence from Elastic Defend and the proposed host isolation. Isolation cuts off the host and may remove SSM access; decline it live unless you intend to reset the host.
- Rule Tuning: show the proposed change for a rule behind the alerts marked false positive.

Every Worker runs at Manual autonomy, so a person approves each action.

### 7.8 If something goes wrong

| Situation | Action |
|---|---|
| Dashboard panels empty | Check `results/promql-mode.txt`, confirm remote write with `scripts/validate.sh` check 2, check the time picker |
| Rule has not fired | Confirm the fault is on and the load generator is running (`scripts/generate-load.sh status`); the rule needs at least 20 payments requests in 5 minutes |
| Workflow did not run | Attach it to the rule: Alerts > Manage rules > Actions > Workflows, then run it manually from Workflows |
| Agent answer is vague | Ask again with the time range: "why was payments slow in the last 15 minutes?" |
| NightShift has no detection | It needs 40 minutes to 2.5 hours of fault data; leave the fault on and use the Agent Builder answer |
| AlertZero Proposed actions empty | Run each Worker on demand and check View execution history |
| Attack Discovery shows one attack | Show it; generate the synthetic Linux chain with `scripts/.venv/bin/python scripts/generate_data.py --only chain2 --include-chain2-synthetic --yes` |

### 7.9 Detection engineering (8 min)

Open Security > Rules and filter on the tag `Bank Demo`. These four rules are code in `config/security/custom-rules/`, deployed with `scripts/deploy-custom-rules.sh`, so they are reviewed and versioned like any other change.
- EQL sequence: open "Word Macro PowerShell Followed by LSASS Dump". It matches a sequence on one host within 15 minutes, which a single-event rule cannot express. Show the alert on WIN-PAY-04.
- ES|QL rule: "Unsigned Binary Executed on Multiple Hosts" aggregates across hosts and catches `svcupdate.exe` moving from WIN-PAY-04 to WIN-CARD-01.
- Threshold and query rules: encoded PowerShell volume per account, and `sc.exe` creating a service on a remote host.
- Coverage: each rule maps to a MITRE ATT&CK technique. Open the MITRE panel on "Bank SOC Overview" to show alerts by tactic.

Tuning (needs the rules untuned at the start):
1. Show the "Burst of Encoded PowerShell by One Account" alert. The account is `svc-deploy`, the deployment automation, so this is noise.
2. Run `scripts/tune-rules.sh`. It attaches a narrow exception: the `svc-deploy` account AND a parent of `ccmexec.exe` or `ansible-runner.exe`. Encoded PowerShell under any other account or parent still alerts.
3. Load fresh data with `scripts/.venv/bin/python scripts/generate_data.py --spread-minutes 3 --yes`, wait about 10 minutes, and show that the rule produces no new alert. Existing alerts stay open; exceptions only apply to future runs.
4. `scripts/tune-rules.sh --revert` removes the exceptions so the demo can be run again.

Tested result: the custom threshold rule went from 1 alert before tuning to 0 after. The same exception is also attached to the prebuilt rule "PowerShell Suspicious Payload Encoded and Compressed", but that rule had no alerts in either period, so its effect was not demonstrated.

### 7.10 Kibana dashboards (10 min)

- "Bank SOC Overview" (Security project, last 24 hours): alert totals, critical and high, hosts and rules, alerts over time by severity, top rules, top hosts, MITRE tactics, and the custom-rules table. Every panel is an inline ES|QL query, defined in `config/security/dashboard-soc-overview.json`.
- "Bank Payments Service Health" (Observability project, last hour): requests, 5xx error rate, payments p95 latency, requests and p95 latency by service, 5xx errors by service, an endpoint table and recent warnings and errors. These come from the application logs; with the fault running, only payments degrades. The endpoint table parses method and path from the log message.
- "Bank Prometheus Overview" (section 7.2) shows the same incident from the Prometheus metrics. Compare the two: metrics through PromQL, logs through ES|QL, in one place.

### 7.11 Observability alerts and traces (4 min)

- Alerts: with the errors fault on, open Observability > Alerts. "Bank - 5xx errors by service" fires for payments only (it is grouped by service), and the burn-rate rule on the "Payments availability" SLO fires once the error budget burns faster than 14.4 times the allowed rate. Open the SLO to show availability against the 99% target. All of these are rules in `config/observability/alerts/`, deployed with `scripts/deploy-obs-alerts.sh`.
- Traces: open Applications > Service inventory. The payments service calls card-auth and fraud-check, so a single trace spans three services. With the fault on, open a failed `POST /payments/transfer` trace to show the 500 and its downstream calls. About 37% of traces in testing spanned more than one service.
- The latency rule is quiet under the errors fault. To show it, run `scripts/trigger-incidents.sh start latency` (not yet exercised in testing).

## 8. After the demo

Stop the fault and the load: `scripts/trigger-incidents.sh stop` and `scripts/generate-load.sh stop`. Remove the attack artifacts from host B with `scripts/attack.sh --cleanup` (skip if isolated). For a fresh run: `scripts/reset-demo.sh --yes --regenerate`. Otherwise tear down.

## 9. Troubleshooting

| Symptom | Likely cause | Action |
|---|---|---|
| EC API key check is not 200 | Expired or wrong organisation key | Create a new key, export it |
| AWS account check fails | Environment credentials override the profile | Unset `AWS_ACCESS_KEY_ID` and related variables, use `AWS_PROFILE=company` |
| Scripts report "cannot reach" a URL | Project still starting or wrong `infra.json` | Wait and re-run; check the URL in `shared/infra.json` |
| No `metrics-*.prometheus-*` data | Remote write failing on host A | Through SSM: `docker logs prometheus`, check the API key privileges (create_doc, auto_configure) |
| `attack.sh` says instance not online | SSM agent not up yet | Wait three minutes and retry |
| Fewer than 60 alerts | Rules not enabled or events not matching | Security > Rules; `scripts/wait-for-alerts.sh` lists alerts by rule and by false-positive group |
| `setup-venv.sh` fails on pip-audit | Vulnerable dependency | Bump the pinned version in `scripts/requirements.txt` and re-run |
| Agent not Healthy in Fleet | Host still booting or no egress | Through SSM: `sudo tail -n 100 /var/log/user-data.log`, `sudo elastic-agent status` |

## 10. Cost note

Both projects and both hosts bill by the hour. NightShift, Agent Builder and AlertZero use managed LLM tokens. A demo day costs little; a project left running for weeks does not. Tear down the same day when possible.

## 11. Teardown

```bash
export EC_API_KEY=<a valid key for the same organisation>
export AWS_PROFILE=company
terraform/scripts/destroy-wrapper.sh
```

The wrapper checks the Elastic Cloud key, confirms AWS account 461485115270, then runs `terraform destroy`, including the GuardDuty cleanup of the VPC. If destroy fails, read the error, fix the cause and re-run the wrapper to confirm. Known blockers: Fleet agent policy still assigned to agents (unenroll the agents), an expired `EC_API_KEY` (export a fresh one), a stale IP allowlist (update it to your current IP). Do not use `-refresh=false` or `terraform state rm` on the projects, which would leave them billing.

After destroy, confirm in the Elastic Cloud console that both projects are gone and in the AWS console that no instances, volumes or VPC remain for this demo.

## 12. Files

| Path | Purpose |
|---|---|
| `terraform/` | Projects, hosts, network, enrollment, `shared/infra.json` |
| `config/observability/` | Fleet packages, PromQL queries, dashboards (`dashboard.json`, `dashboard-payments-health.json`), rule, Observability alerts and SLO (`alerts/`), connector, Workflow, Agent Builder |
| `config/security/` | Advanced settings, packages, Defend policy, prebuilt rules, custom rules (`custom-rules/`), tuning exceptions (`exceptions.json`), SOC dashboard (`dashboard-soc-overview.json`), false-positive actions |
| `config/host-a/` | Docker compose bundle for the banking services and load generator |
| `scripts/` | Configure, load, fault, attack, data, validate, reset, and the local control panel (`control-panel-local.sh`, page in `control-panel/`) (see `scripts/README.md`) |
| `results/` | Logs and `validation.json` |
