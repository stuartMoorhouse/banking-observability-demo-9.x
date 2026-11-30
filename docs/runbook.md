# Banking Observability Demo Runbook

Step-by-step guide to deploy, run, present and tear down the demo. It covers Prometheus metrics queried with the PromQL command in ES|QL, an alert that runs a Workflow and opens a Case, Agent Builder, NightShift (Observability project), and AlertZero (Security project).

NightShift and AlertZero are Preview features and several API paths used by the scripts were written from documentation. Where a step cannot be automated, the script prints the manual UI step. Reference: https://www.elastic.co/docs/reference/query-languages/esql/commands/promql

## 1. What gets built

| Part | What it is |
|---|---|
| Observability Serverless project (Complete tier) | Receives Prometheus remote write, service logs, host metrics. Hosts the dashboard, alert rule, Workflow, Agent Builder agent, NightShift |
| Security Serverless project | Receives synthetic events and Elastic Defend telemetry. Hosts the rules, alerts and AlertZero |
| Host A (EC2) | Four banking services (payments, accounts, card-auth, fraud-check), node_exporter, Prometheus, load generator, Elastic Agent for logs |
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
| `config/observability/` | Fleet packages, PromQL queries, dashboard, rule, connector, Workflow, Agent Builder |
| `config/security/` | Advanced settings, packages, Defend policy, prebuilt rules, false-positive actions |
| `config/host-a/` | Docker compose bundle for the banking services |
| `scripts/` | Configure, load, fault, attack, data, validate, reset (see `scripts/README.md`) |
| `results/` | Logs and `validation.json` |
