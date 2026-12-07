# Banking Observability Demo Runbook

Step-by-step guide to deploy, run, present and tear down the demo. It covers Prometheus metrics queried with the PromQL command in ES|QL, an alert that runs a Workflow and opens a Case, Agent Builder, NightShift (Observability project), and AlertZero (Security project).

NightShift and AlertZero are Preview features and several API paths used by the scripts were written from documentation. Where a step cannot be automated, the script prints the manual UI step. Reference: https://www.elastic.co/docs/reference/query-languages/esql/commands/promql

## Demo flow at a glance

Story: Prometheus metrics in Elastic, queried with PromQL, then an incident followed through alert, Workflow, Case and agent, then the Security side. Detail in section 7.

| Step | Section | Min | Show |
|---|---|---|---|
| 1 | 7.1 | 5 | Prometheus remote write, PromQL in ES\|QL (Discover, p99 chart) |
| 2 | 7.2 | 3 | "Bank Prometheus Overview" dashboard |
| 3 | 7.3 | 3 | Fault on: payments p99 and error ratio climb, other services healthy |
| 4 | 7.4 | 5 | Alert fires, Workflow runs, Case opened with evidence |
| 5 | 7.5 | 4 | Agent Builder: "why is payments slow?" |
| 6 | 7.6 | 4 | NightShift detection (needs the fault running 40 min to 2.5 h) |
| 7 | 7.7 | 6 | AlertZero Workers: triage, Attack Discovery, endpoint, rule tuning |
| 8 | 7.9 | 8 | Custom detection rules, MITRE coverage, tuning |
| 9 | 7.10 | 10 | SOC, Payments Service Health and Prometheus dashboards |
| 10 | 7.11 | 4 | Observability alerts, SLO burn rate, traces |
| 11 | 7.12 | 5 | Optional: Elastic Security MCP App in Claude Desktop (triage, attacks, cases from chat) |

Metrics first (steps 1 to 3), incident response (4 to 6), Security (7 to 8), wrap-up views (9 to 10), optional MCP App (11). Start the fault early.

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
- Rule tuning is proposed by AlertZero (section 7.9), not applied here. `config/security/exceptions.json` and `scripts/tune-rules.sh` are a hand-written fallback, not part of the normal flow.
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
- Security alert queue card (Controls tab): open Security alerts against the one real incident, refreshed every 3 seconds, with Flood the queue and Reset buttons. Used in section 7.7.
- Demo steps: Load security data, Run attack on host B, Mark false positives, Check AlertZero rule proposals, Check acceptance criteria, Clean up the attack, Reset the demo data. Each is a Run button; output streams into the page. One step runs at a time and Stop ends it. Reset the demo data asks for confirmation.
- "Data flowing into Elastic" card on Controls: one row per way data reaches the Observability project (Prometheus remote write, OTel traces, OTel metrics, Filebeat logs, Elastic Agent host metrics), with the documents received in the last 10 minutes and the age of the newest. Green means newest under 2 minutes old, so a dead remote write or collector shows up before you present.
- Scenario, Architecture and Links tabs for the Observability and Security projects. The Architecture drawing labels each arrow with the stream it lands in.
- The fault tile follows the Prometheus gauge `bank_fault_active`, so it shows a fault set outside the panel as a plain "On" (without the mode). The load tile shows the last rate set from the panel and says "Not set" until you pick one.
- It uses your own credentials: the project credentials in `shared/infra.json` and your AWS profile. It binds to `127.0.0.1`, rejects other Host headers and POSTs without the `X-Demo-Panel` header, and can only run the fixed commands in `scripts/control_panel_local.py`.

## 4.4 Elastic Security MCP App (Claude Desktop, optional)

Elastic's open-source reference MCP App (https://github.com/elastic/example-mcp-app-security, public preview, not a supported product feature). It runs on your laptop and puts interactive Security dashboards (alert triage, Attack Discovery, cases, detection rules, threat hunt) inside the chat. It uses the Security project only.

Already prepared (the credential files are kept outside the repository so secret scans of the project stay clean):
- `shared/mcp-app/example-mcp-app-security.mcpb` (git-ignored): release v1.0.9 bundle for Claude Desktop. It contains no credential.
- `~/.config/banking-demo/mcp-app/connection.json`: the Elasticsearch URL, Kibana URL and API key for the Security project. The key is named `mcp-app-demo`, inherits the project admin role, and expires 30 days after creation. Mode 600.
- `~/.config/banking-demo/mcp-app/clusters.json`: the same connection in the format the app reads from `CLUSTERS_FILE`. Mode 600.

Install (one time):
1. Double-click `shared/mcp-app/example-mcp-app-security.mcpb`. Claude Desktop asks for three values: Elasticsearch URL, Kibana URL and API key. Copy them from `connection.json` (`jq -r '.elasticsearchUrl, .kibanaUrl, .elasticsearchApiKey' ~/.config/banking-demo/mcp-app/connection.json`). Leave SSL verification on.
2. Start a new chat and confirm the Elastic Security tools are listed.

Checked without Claude Desktop: the key authenticates against Elasticsearch and Kibana, can read the 510 alerts, and the bundled server starts and lists 46 tools. The inline UI itself has not been exercised.

If the Security project is rebuilt, its URLs and the key change: create a new key (Kibana > Stack Management > API Keys, or `POST /_security/api_key` on the project) and reinstall or reconfigure the bundle. The app also sends anonymised usage events to Elastic when Kibana telemetry is opted in (see the repo's `docs/telemetry.md`).

For Claude Code instead, no inline UI is shown, only text: `claude mcp add elastic-security -e CLUSTERS_FILE=$HOME/.config/banking-demo/mcp-app/clusters.json -- node <path to dist/main.bundle.mjs from the unzipped .mcpb> --stdio`.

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

The script waits for both agents to be Healthy, starts the load generator, starts the payments fault, creates the Python environment (with `pip-audit`), indexes the synthetic security data, runs the attack on host B, waits for at least 60 alerts, and marks the admin-script and backup-job alerts as false positives for Rule Tuning. The encoded PowerShell alerts of the custom threshold rule are marked too (`scripts/mark-false-positives.sh` run again, or the Mark false positives button, once those alerts exist). Logs are written to `results/`.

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
6. Detection engineering through AlertZero: the Rule Tuning Worker needs analyst decisions to learn from and there is no API to start it, so do this by hand 30 to 60 minutes before presenting:
   1. Load fresh security data (`generate_data.py`) and wait for the `Bank Demo` rules to alert.
   2. Run Mark false positives (`scripts/mark-false-positives.sh`). It tags and closes the `svc-deploy` encoded PowerShell alerts (prebuilt and custom rule) and the backup job alerts as False Positive.
   3. Run the Rule Tuning Worker from Workflows, not from AlertZero (per the Elastic docs, "Run a Worker on demand"): turn on the advanced setting Show managed workflows, open Workflows, select View > Managed, find the Rule Tuning Worker and select Run in its row. Do not start it from the workflow editor that View executions opens: that is a test run. The Worker must be turned on, and a rule only qualifies when it meets the Rule Tuning thresholds (Analysis window, False positive count and False positive rate, under Configure Worker settings). To see a run or a failure: Watches > Detection Watch > Rule Tuning settings > View executions. Output is LLM-driven: if nothing comes back, run it once more.
   4. Run Check AlertZero rule proposals (`scripts/check-alertzero-proposals.sh`) and confirm the "Review rule for tuning" items are listed. Leave them for the demo, except one review you approve to get the second, actual change proposal ready (see section 7.9).
   If AlertZero proposes nothing after two runs, use the fallback in section 7.9.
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

### 7.7 Alert flood to one incident (6 min)

The story: a SOC drowning in alerts, and AlertZero finding the one that matters. Keep the control panel's "Security alert queue" card on a second screen or share it beside Kibana. It reads "N alerts, 1 incident" and refreshes every 3 seconds.

Before you start: run Load security data shortly before (rules look back 30 to 60 minutes), run each Worker once, and run Check AlertZero rule proposals to confirm Alert Triage close proposals exist. If you need a clean queue, use Flood the queue (or Reset on the card). Do not approve anything in advance.

1. Open Security > Alerts. Show the hundreds of open alerts and say that no team can read them all. The panel card shows the same number, with one incident among it.
2. Open AlertZero > Proposed actions. Alert Triage has queued a close proposal for each false-positive group (vulnerability scanner, developer installers, backup jobs, `svc-deploy` encoded PowerShell). Open one and show the evidence AlertZero gathered.
3. Approve the first group. The panel count drops by that group's size. Switch to Security > Alerts and refresh to show the same drop in Kibana.
4. Approve two more groups. Each approval is a visible step down. Every Worker runs at Manual autonomy, so the audience sees that a person makes each call and AlertZero does the reading.
5. When only the attack remains, the card turns green and reads "N alerts, 1 incident". Open Attack Discovery: the attack on WIN-PAY-04 and WIN-CARD-01 for user jdoe, with the plain-language narrative and MITRE mapping (Outlook to Word to encoded PowerShell, credential access against LSASS, lateral movement to the card system).
6. Open Endpoint Analysis for the real attack on host B and show the Elastic Defend evidence and the proposed host isolation. Isolation cuts off the host and may remove SSM access; decline it live unless you intend to reset the host.
7. Finish with Rule Tuning: show the proposed change for a rule behind the alerts marked false positive, so next time the noise never reaches the queue.

Notes: the count falls only when a close proposal is approved, not on its own. The card counts open alerts; the "1 incident" is the attack on the two attack hosts and shows 0 if no alert on them is open. To run the story again, use Reset on the card.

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

Tuning, proposed by AlertZero:
1. Show the "Burst of Encoded PowerShell by One Account" alerts and the 150 "Suspicious Windows Powershell Arguments" alerts. The account is `svc-deploy`, the deployment automation, so this is noise that would otherwise be tuned by hand. An analyst has already closed some of these as False Positive.
2. Open Security > AlertZero > Proposed actions > Configure. The Rule Tuning Worker lists "Review rule for tuning" items, one per noisy rule, each with why it was picked (for example "150 of 150 alerts (100%) were judged false positives in the last 7 days" for "Suspicious Windows Powershell Arguments"). Approving a review makes the agent study those false positives and propose the actual change to the rule; that second proposal is approved separately, and the rule only changes then. Rule changes always wait for a person, even at higher autonomy levels.
3. Load fresh data with the Load security data step, wait about 10 minutes, and show the approved change keeps the rule quiet for `svc-deploy` while other accounts still alert. Existing alerts stay open; a rule change only affects future runs.

Observed in this project: after marking 292 alerts, Rule Tuning proposed reviews for five rules: Suspicious Windows Powershell Arguments (150 of 150), Volume Shadow Copy Deleted or Resized via VssAdmin (81 of 81), Backup Deletion with Wbadmin (37 of 37), Volume Shadow Copy Deletion via WMIC (32 of 32) and Cron Job Created or Modified (99 of 151). It did not propose one for the custom "Burst of Encoded PowerShell by One Account" rule, which had only 2 marked alerts, so the custom rule's tuning is not covered by AlertZero here (the fallback below does it). Not yet tested: approving a review, what change the agent then proposes, and what approving that change does to the rule. To have the second proposal ready for the talk, approve one review (the PowerShell one) in pre-flight, wait for the change proposal, and keep the approval of that change for the demo.

Fallback if no rule change is proposed after two runs of the Worker: `scripts/tune-rules.sh` attaches a hand-written narrow exception (the `svc-deploy` account AND a parent of `ccmexec.exe` or `ansible-runner.exe`) to the custom threshold rule and the prebuilt PowerShell rule, and `scripts/tune-rules.sh --revert` removes it. Tested with that fallback: the custom threshold rule went from 1 alert before tuning to 0 after; the prebuilt rule had no alerts in either period, so its effect was not demonstrated.

### 7.10 Kibana dashboards (10 min)

- "Bank SOC Overview" (Security project, last 24 hours): alert totals, critical and high, hosts and rules, alerts over time by severity, top rules, top hosts, MITRE tactics, and the custom-rules table. Every panel is an inline ES|QL query, defined in `config/security/dashboard-soc-overview.json`.
- "Bank Payments Service Health" (Observability project, last hour): requests, 5xx error rate, payments p95 latency, requests and p95 latency by service, 5xx errors by service, an endpoint table and recent warnings and errors. These come from the application logs; with the fault running, only payments degrades. The endpoint table parses method and path from the log message.
- "Bank Prometheus Overview" (section 7.2) shows the same incident from the Prometheus metrics. Compare the two: metrics through PromQL, logs through ES|QL, in one place.

### 7.11 Observability alerts and traces (4 min)

- Alerts: with the errors fault on, open Observability > Alerts. "Bank - 5xx errors by service" fires for payments only (it is grouped by service), and the burn-rate rule on the "Payments availability" SLO fires once the error budget burns faster than 14.4 times the allowed rate. Open the SLO to show availability against the 99% target. All of these are rules in `config/observability/alerts/`, deployed with `scripts/deploy-obs-alerts.sh`.
- Prometheus rule: "Bank - Prometheus 5xx ratio above 5% by service" (Observability > Alerts > Manage rules, tag Prometheus) evaluates the same 5xx signal as the dashboard, from the Prometheus remote write data with the TS command, so the incident is also caught from metrics and not only logs. It fires for payments only under the errors fault and stays quiet under the latency fault.
- Traces: open Applications > Service inventory. The payments service calls card-auth and fraud-check, so a single trace spans three services. With the fault on, open a failed `POST /payments/transfer` trace to show the 500 and its downstream calls. About 37% of traces in testing spanned more than one service.
- The latency rule is quiet under the errors fault. To show it, run `scripts/trigger-incidents.sh start latency` (not yet exercised in testing).

### 7.12 Elastic Security MCP App (5 min, optional)

In Claude Desktop, with the MCP App installed (section 4.4). The point: the SOC work from the Security project, done from a conversation, with the same data and the same approvals.
- Ask "Triage the open alerts on the Security project". The Alert Triage view lists them with a verdict per alert. Open one to show the process tree.
- Ask "Show me the attacks you can find" to open Attack Discovery, with MITRE mapping and a confidence score. Compare it with AlertZero in 7.7.
- Ask it to open a case for the attack. Open the case in Kibana to show it landed there.
- Ask "Which rules are noisiest?" to show the same noisy rules AlertZero's Rule Tuning picks up (7.9).
- Do not use the Sample Data tool during the demo: it writes its own events and alerts into the project.

Alerts older than the app's time window will not appear, so run "Load security data" shortly before, as for AlertZero. Not yet exercised in testing.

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
| `config/security/` | Advanced settings, packages, Defend policy, prebuilt rules, custom rules (`custom-rules/`), fallback tuning exceptions (`exceptions.json`), SOC dashboard (`dashboard-soc-overview.json`), false-positive actions |
| `config/host-a/` | Docker compose bundle for the banking services and load generator |
| `scripts/` | Configure, load, fault, attack, data, validate, reset, and the local control panel (`control-panel-local.sh`, page in `control-panel/`) (see `scripts/README.md`) |
| `shared/mcp-app/` | Git-ignored: Elastic Security MCP App bundle (no credential). The connection files with the API key are in `~/.config/banking-demo/mcp-app/` (section 4.4) |
| `docs/runbook-ai-assisted.md` | Second runbook (Security project): natural language triage, hunting, rules and dashboards, MCP (Agent Builder server, Claude, Copilot), integrations and Streams pipelines |
| `results/` | Logs and `validation.json` |
