# Scripts

Connection details come from `shared/infra.json` (written by Terraform, schema: `region`, `observability{...}`, `security{...}`,
`host_a`, `host_b`, `s3_bucket`). Flags (`infra_ready`, `config_ready`, `demo_executed`) and the Observability URLs live in
`shared/env.json`. Credentials are passed to curl through mode-600 temp files and are never printed. Requires `bash`, `curl`,
`jq`, `python3`, and the AWS CLI (profile `company`, account 461485115270) for SSM-based scripts.

| Script | Purpose |
|---|---|
| lib.sh | Sourced helpers: `use_project obs\|sec`, `kb_*`/`es_*` wrappers, retry, env flags, AWS/SSM helpers. |
| configure.sh | Runs the two configure scripts, then sets `config_ready`. |
| configure-observability.sh | Fleet packages and logs/system policies, webhook connector, Workflow, alerting rule, Agent Builder tools and agent, dashboard; probes the PROMQL command and records the query form in `results/promql-mode.txt`; prints NightShift manual steps. |
| configure-security.sh | AlertZero advanced settings, Fleet packages, Elastic Defend on the Security policy, prebuilt rules; prints AlertZero onboarding steps. |
| deploy-custom-rules.sh | Creates or updates the custom detection rules in `config/security/custom-rules/` by `rule_id`. `--only PREFIX` deploys one rule. |
| check-alertzero-proposals.sh | Read-only: lists AlertZero proposals by Worker and status and whether any proposal changes a rule (Rule Tuning). `--require` exits 1 if none. Rule Tuning must be started in the UI first; there is no API. |
| tune-rules.sh | Fallback for AlertZero Rule Tuning: creates the exceptions in `config/security/exceptions.json` and attaches them to their rules; `--revert` removes them. Prints open alerts per rule. |
| deploy-dashboards.sh | Creates or updates "Bank SOC Overview" (Security) and "Bank Payments Service Health" (Observability) by title. `sec` or `obs` limits it to one project. |
| deploy-obs-alerts.sh | Creates the `logs.ecs.bank` data view, two custom threshold rules, the payments availability SLO and its burn-rate rule from `config/observability/alerts/`. `--only PREFIX` deploys one file. |
| refresh-host-a.sh | Pulls the current bundle and environment file from S3 onto the live host A over SSM and rebuilds the containers. With no arguments it restarts every service and resets the in-memory fault; name services (for example `control-panel`) to rebuild only those. |
| control-panel-local.sh, control_panel_local.py | Local control panel at `http://localhost:8091` (page in `control-panel/`): fault and load buttons (over SSM, via `trigger-incidents.sh` and `generate-load.sh`), live status from Elasticsearch, and runnable demo steps (security data, attack, mark false positives, check AlertZero proposals, validate, reset) with your own credentials. `--port`. |
| generate-load.sh | `start`, `stop`, `rps N`, `status` for the load generator on host A via SSM. |
| trigger-incidents.sh | `start [latency\|errors]` and `stop` for the payments fault via SSM; prints the UTC timestamp. |
| attack.sh | Benign Defend-detectable simulation on host B via SSM; `--cleanup` removes artifacts. |
| setup-venv.sh, requirements.txt | Creates `scripts/.venv`, installs pinned packages and `pip-audit`, fails on vulnerabilities. |
| generate_data.py | Synthetic bank-themed security events (about 300 false positives in four groups plus the WIN-PAY-04 to WIN-CARD-01 attack chain). `--dry-run`, `--seed`, `--only`, `--fp-count`, `--include-chain2-synthetic`, `--yes`. |
| wait-for-alerts.sh | Waits until `.alerts-security.alerts-*` holds at least N alerts (`--threshold`, `--timeout`). |
| mark-false-positives.sh | Tags and closes selected false-positive alerts as Rule Tuning input. |
| run-demo.sh | Orchestrates agents Healthy, load, fault, data, attack, alert wait. Logs to `results/`. |
| reset-demo.sh | Stops the fault, deletes synthetic events and alerts, optional `--regenerate`. |
| validate.sh | PASS/FAIL/MANUAL for all 12 acceptance criteria; writes `results/validation.json`. `--skip-llm` skips the Agent Builder call. |

Run order: apply infrastructure, `configure.sh`, `deploy-custom-rules.sh`, `deploy-dashboards.sh`, `deploy-obs-alerts.sh`, manual UI steps, `run-demo.sh`, `validate.sh`.
