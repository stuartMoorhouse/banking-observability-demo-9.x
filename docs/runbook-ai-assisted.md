# AI-Assisted Security Runbook

Second runbook for the banking demo. Everything here runs in the Security Serverless project (Complete tier) and uses the Security data from `docs/runbook.md`: the WIN-PAY-04 to WIN-CARD-01 attack chain, the false-positive groups, the four custom rules and Elastic Defend on host B. The Observability project is not used.

It answers three customer questions from a SOC point of view:

1. Can I build dashboards and perform searches using natural language?
2. Do you have MCP services that let us use Copilot (or Claude) to dig through security data?
3. How about setting up collectors and building pipelines?

Deploy and configure first with `docs/runbook.md` (sections 3 to 6, then `run-demo.sh`). The Elastic Security MCP App (runbook section 4.4) is assumed to be installed in Claude Desktop already and is not set up again here.

Status: written from the Elastic docs (checked 2026-12-04) and the repo. Steps marked "not yet exercised" have not been run against this project. Several features are Preview on Serverless; check the label on the docs page before promising one to a customer.

## Flow at a glance

| Step | Section | Min | Show |
|---|---|---|---|
| 1 | 3 | 7 | Elastic AI Agent chat: triage and hunt the attack chain in plain English |
| 2 | 4 | 7 | Natural language detection engineering and a dashboard built from the alert |
| 3 | 5 | 8 | MCP: Claude Desktop (and VS Code Copilot) querying the Security project |
| 4 | 6 | 8 | Collectors and pipelines: Elastic Agent integration, Streams, custom integration |

Run `scripts/run-demo.sh --yes` at least 30 minutes before so alerts exist (rules run about every 5 minutes). Do not run `reset-demo.sh` shortly before presenting; it deletes the alerts.

## 1. What is already in place

| Item | Detail |
|---|---|
| Data | `logs-endpoint.events.process/network/file/library/api-*` (synthetic chain and false positives, plus Defend from host B) |
| Alerts | `.alerts-security.alerts-*`: about 170 alerts across prebuilt and four custom rules (`config/security/custom-rules/`) |
| Chain | WIN-PAY-04 (Outlook, Word macro, encoded PowerShell, `svcupdate.exe`, LSASS access) then `sc.exe` to WIN-CARD-01; user `jdoe`, C2 `203.0.113.50` |
| Agent | `elastic-ai-agent` (default chat agent in Security). The Alert analysis workflow already points to it (`config/security/advanced-settings.json`) |
| Dashboard | "Bank SOC Overview" (`config/security/dashboard-soc-overview.json`) |
| Packages | `endpoint`, `system`, `windows`, `elastic_agent`, `security_detection_engine` (`config/security/fleet-packages.json`) |
| Host B | Ubuntu with Elastic Agent and Elastic Defend |

Prerequisites: an LLM connector available to Agent Builder (the alert analysis workflow already uses one), and a user with access to the Security project. Dashboards saved from chat need the All privilege for Dashboard.

## 2. Pre-flight (30 minutes before)

1. `scripts/validate.sh`: criterion 9 passes (alerts at least 60, chain and false-positive groups covered).
2. Open Agents in Security Kibana, select the Elastic AI Agent, and ask "How many open alerts are there and which rules fired most?" once to warm up.
3. Enable the skills you will use on the Elastic AI Agent: alert-analysis, threat-hunting, entity-analytics, detection-rule-edit, and the dashboards skill. Skills can also be invoked with a slash command such as `/threat-hunting`. The settings location is described in "Elastic AI Agent, skills, and tools in Elastic Security" (not yet checked in this project).
4. Entity risk scores need Entity Analytics turned on, and Elastic Security Labs correlation needs the Security labs content installed from GenAI Settings. Decide whether you will show those; if not, skip the prompts that depend on them (marked below).
5. Create the scoped MCP API key (section 5.1) and add it to Claude Desktop. Confirm the tools list appears in a new chat.
6. For section 6, confirm host B is online in Fleet > Agents and note its policy name.

## 3. Natural language triage and hunting (7 min)

Open the alerts page, open one WIN-PAY-04 alert (for example "Bank - Word Macro PowerShell Followed by LSASS Dump"), and select Add to chat in the flyout. This attaches the alert and activates alert-analysis. Point: the analyst does not pivot between pages; the agent pulls the context.

Prompts, in order:
1. "What's the context on this critical alert?" Finds alerts sharing `host.name`, `user.name`, `source.ip` or `destination.ip`. (Security Labs correlation only if the content is installed.)
2. "Find alerts related to this one over the last 7 days." Should surface WIN-CARD-01 and the `sc.exe` alert.
3. "Should we escalate this alert?" Returns a disposition with reasoning. Compare with what AlertZero decides in runbook 7.7.
4. "Hunt for lateral movement from WIN-PAY-04 in the last 24 hours." Activates threat-hunting and runs ES|QL over process and network data.
5. "Which events show jdoe talking to 203.0.113.50?" Free-form search; open the ES|QL it ran and paste it into Discover to show it is plain ES|QL.
6. Only if Entity Analytics is on: "Which hosts have the highest risk scores?" and "Is WIN-PAY-04 a high-impact asset?"
7. Contrast with noise: "Which rules produced the most false positives?" Matches the noisy rules AlertZero's Rule Tuning picks up (runbook 7.9).

Talk-track points:
- The agent shows the tools and queries it used, so answers are checkable.
- Tools run with the signed-in user's privileges.
- Do not ask it to isolate a host or change a policy unless you want to demo the confirmation step: those actions require an explicit confirm in chat, and host B should stay as is for the demo.

## 4. Natural language detection engineering and dashboards (7 min)

### 4.1 Write a rule from a sentence

1. Detection rules (SIEM) > Create a rule > AI rule creation. A flyout opens with a prefilled prompt.
2. Ask: "Create an ES|QL rule that detects PowerShell making an outbound network connection to a non-private IP, with MITRE ATT&CK mappings." The agent drafts severity, risk score, MITRE mappings and the query, shown as a rule attachment.
3. Refine in chat: "Add the Execution tactic TA0002 and technique T1059.001" and "Raise severity to high".
4. Validate against history before saving: "How many historical alerts would this rule have generated in the last 30 days?" (detection to validation flow: threat-hunting reruns the query as a retrospective search).
5. Do not click Apply to creation / Update rule unless you will delete the rule after. If you do, name it clearly (for example "Demo - AI drafted") and delete it in teardown.

Only ES|QL rules are supported by this skill. Rules can also be passed to chat with Add to chat from the rule details page.

### 4.2 Alert to dashboard

Continue in the same chat from an alert (section 3):
1. "Create a dashboard to track alerts like this going forward." The dashboards skill composes a dashboard with filters for the rule, entities and severity.
2. Select Preview to open the canvas next to the chat; KQL, filters and time range work before saving.
3. Refine: "Add a panel with alert count by host" and "Change the severity panel to a bar chart".
4. Select Save, review title and description, then Edit in Dashboards to show it is an ordinary Kibana dashboard.

Notes:
- Agent dashboards are in-memory until saved; saving again from the same conversation overwrites the saved dashboard.
- Panels are ES|QL (Lens), Vega-Lite, markdown and sections. If the result is poor, name the index (`.alerts-security.alerts-*` for alerts, `logs-endpoint.events.process-*` for events) and the time range in the prompt. The docs recommend a higher-tier model for ES|QL-heavy dashboards.
- Save under a new title. Do not overwrite "Bank SOC Overview".
- Not yet exercised against this project.

## 5. MCP: Claude and Copilot over the Security data (8 min)

Elastic Agent Builder is an MCP server. Endpoint: `{KIBANA_URL}/api/agent_builder/mcp` (or `{KIBANA_URL}/s/{SPACE_ID}/api/agent_builder/mcp` for a custom space). External MCP hosts get the same Agent Builder tools: built-in tools, custom tools and Workflows. The docs list Claude Desktop, Cursor and VS Code (GitHub Copilot) as supported hosts.

Two MCP connections to the same Security project are then available in Claude Desktop. Keep them straight:

| Server | What it gives | Best for |
|---|---|---|
| Elastic Security MCP App (already installed) | Interactive views: alert triage, Attack Discovery, cases, rules | Showing the SOC workflow inside the chat |
| Agent Builder MCP server (this section) | The Agent Builder tools (ES|QL, search, index mapping, custom tools, Workflows) | Free-form data digging from any MCP host, including Copilot |

### 5.1 Create a scoped API key (once)

In Security Kibana > Dev Tools, create a read-only key limited to the Security data and expiring in 7 days:

```json
POST /_security/api_key
{
  "name": "mcp-sec-agentbuilder-demo",
  "expiration": "7d",
  "role_descriptors": {
    "mcp-access": {
      "cluster": ["monitor_inference"],
      "indices": [
        { "names": ["logs-endpoint.events.*", "logs-windows.*", "logs-system.*",
                    ".alerts-security.alerts-*"],
          "privileges": ["read", "view_index_metadata"] }
      ],
      "applications": [
        { "application": "kibana-.kibana",
          "privileges": ["feature_agentBuilder.read", "feature_actions.read"],
          "resources": ["space:default"] }
      ]
    }
  }
}
```

Save the returned `encoded` value to a mode 600 file outside the repository such as `~/.config/banking-demo/mcp-app/sec-agentbuilder-key.txt`. Never paste it into chat, the repo or a screenshot. Without `feature_agentBuilder.read` the endpoint returns 403.

This is deliberately narrower than the key the Security MCP App uses (project admin role, 30 days). If a tool fails on an index, widen the key for that index only (for example the entity risk indices if Entity Analytics is on), not to `*`.

### 5.2 Connect Claude Desktop

Add next to the Security MCP App entry in `claude_desktop_config.json` (docs format, via `mcp-remote`):

```json
{
  "mcpServers": {
    "elastic-agent-builder-sec": {
      "command": "npx",
      "args": ["mcp-remote", "${KIBANA_URL}/api/agent_builder/mcp",
               "--header", "Authorization:${AUTH_HEADER}"],
      "env": {
        "KIBANA_URL": "<Security Kibana URL from shared/infra.json: security.kibana_url>",
        "AUTH_HEADER": "ApiKey <encoded key>"
      }
    }
  }
}
```

Restart Claude Desktop. The URL is `jq -r .security.kibana_url shared/infra.json`.

Claude Code instead: `claude mcp add --transport http elastic-sec "$KIBANA_URL/api/agent_builder/mcp" --header "Authorization: ApiKey $SEC_MCP_KEY"` with both variables set in the shell, not typed into history.

### 5.3 Connect GitHub Copilot in VS Code

Add the same URL and `Authorization: ApiKey ...` header as an HTTP server in VS Code's MCP configuration (`mcp.json`), with the key as a prompted input variable rather than stored text. Then ask in Copilot Chat in agent mode. Not yet exercised: confirm the `mcp.json` shape in the VS Code docs before the demo.

### 5.4 Serverless OAuth option

On Serverless the docs also describe OAuth 2.1 through an application connection: each analyst consents separately and acts with their own live permissions, with no shared key and revocation per person. Use this for the "how do we roll this out to a SOC team without sharing a key" question. Setup is on the docs page "Connect an MCP host to Elastic Agent Builder". Not yet exercised.

### 5.5 What to ask

In Claude Desktop, new chat:
1. "Using the Elastic tools, what are the five noisiest detection rules in the last 7 days?" Uses ES|QL over `.alerts-security.alerts-*`.
2. "Show every process started by WINWORD.EXE on WIN-PAY-04 and what it launched." Over `logs-endpoint.events.process-*`.
3. "Which hosts connected to 203.0.113.50, and which process made the connection?" Over `logs-endpoint.events.network-*`.
4. "Write the ES|QL for a rule that finds rundll32 calling comsvcs.dll MiniDump, then run it as a search and tell me how many events match." Shows generate and execute.
5. Both servers together: "Triage the open alerts on the Security project" (the MCP App renders the Alert Triage view), then "now dig into the process tree for WIN-PAY-04 with the Elastic tools" (the Agent Builder server). Say plainly that these are two connections and the model joins the answers.

Talk-track points:
- Read-only key, Security indices only, 7-day expiry: the customer controls the blast radius.
- Same tools whether the analyst is in Kibana, Claude or Copilot.
- Some built-in tools are not available over MCP (for example `platform.core.create_visualization` and most cases tools), so dashboards and cases belong in Kibana chat or the MCP App (runbook 7.12).
- Do not use the MCP App's Sample Data tool during this demo; it writes its own events and alerts into the project.

Reset after the demo: delete the key (`DELETE /_security/api_key` with the key id) and remove the entries from the client configs.

## 6. Collectors and pipelines for security data (8 min)

Security needs ECS-normalized data, because detection rules, dashboards and entity views key on fields such as `host.name`. This section shows the three ways data gets in and gets shaped. Docs: "Ingest data to Elastic Security".

### 6.1 What is already collecting (2 min)

- Fleet > Agents: host B is Healthy with Elastic Defend (process, network, file, library, API telemetry into `logs-endpoint.events.*`).
- Integrations: `endpoint`, `windows` and `system` are installed; the Windows ones feed the synthetic data's rules.
- Point: integrations collect and normalize to ECS in one step; Elastic Managed integrations (no agent to run) are available for many cloud sources.

### 6.2 Add a collector integration live (3 min)

Add the System integration to the Security agent policy so host B also ships Linux auth and syslog data:
1. Fleet > Agent policies > the policy host B uses > Add integration > System > Add System.
2. Keep defaults, save and deploy. Fleet pushes the change to host B without touching Defend.
3. In Discover (ES|QL): `FROM logs-system.auth-* | LIMIT 20` to show events arriving, then open Data Quality dashboard > Check now for that index to show ECS compatibility.
4. Optional: install the prebuilt rules that match this data and show them in the rules list. Do not enable more rules during the demo; the alert count target depends on the current set.

Cautions: this changes the Fleet policy outside Terraform (it is removed when the project is destroyed). Delete the System package policy afterwards if you want the policy as `configure-security.sh` left it. Host B also runs the attack simulation; do the add after `scripts/attack.sh` has finished. Not yet exercised.

### 6.3 Shape the data with Streams (3 min)

Streams processing builds the ingest pipeline for a data stream without editing JSON. Docs: "Process your documents with Streams". AI pipeline suggestions are Preview on Serverless Security projects and need a Generative AI connector.
1. Open Streams from the navigation and select the System auth stream (`logs-system.auth-*`). Selecting a classic data stream may differ from the wired streams used in the Observability project; confirm the stream appears (not yet checked).
2. Open the Processing tab. Data preview loads 100 sample documents.
3. Select Suggest a pipeline. Streams groups similar messages, sends samples to the LLM (about 1000 to 5000 tokens per iteration) and proposes processors. Accept or Reject; Regenerate if needed.
4. Show the preview: parsed vs failed percentage, which processor caused failures, and the mapping-conflict check that runs before saving.
5. Manual path: Create processor > Grok > Generate pattern, then switch to YAML mode to show the Streamlang the customer can keep in source control.
6. Do not save during the demo unless the pipeline is harmless. Saving applies to future data only and adds a managed pipeline `<data_stream>@stream.processing` called from a `@custom` pipeline.

Fallback if the auth stream has too little data or Streams does not list it: use the Observability-style demo on any stream with free-text `message`, or demo only the preview and discard.

### 6.4 Sources with no integration: custom integration (optional talking point)

For an in-house application with no integration, Automatic Import builds one from a sample of the data: an LLM maps it to ECS and creates the integration, without code. It needs an LLM connector and an Enterprise subscription or the Complete tier (this project is Complete). Supported collection methods include files, cloud storage, Kafka, TCP and UDP. For HTTP API sources and full control over the package, Elastic offers integration skills for AI coding tools (Cursor, Claude Code, Codex), which are in beta. Beats, Logstash and third-party collectors such as Cribl also work; map fields to ECS and add custom indices to `securitySolution:defaultIndex`. Not exercised here; present it as a capability, not a live demo.

## 7. If something goes wrong

| Symptom | Action |
|---|---|
| Agent answers without calling tools | Ask for the ES|QL it used; if none, say so and run the query in Discover |
| Skill does not activate | Invoke it with the slash command (`/threat-hunting`) or attach the alert with Add to chat |
| Entity risk or Labs prompts return nothing | Entity Analytics or Security labs content is not on; skip those prompts |
| Dashboard preview is empty | Name the index and time range in the prompt; alerts are in `.alerts-security.alerts-*` |
| No related alerts for the chain | Alerts older than the window or deleted by `reset-demo.sh`; rerun `run-demo.sh` and wait 10 minutes |
| Claude Desktop shows no Elastic tools | Restart the app; check the key has not expired and `feature_agentBuilder.read` is set (403 means missing) |
| MCP tool returns no data | The key's index patterns are too narrow; add the index it queried |
| Suggest a pipeline does nothing | Check a Generative AI connector is selected; use the manual Grok path |

## 8. Teardown of this runbook's additions

- Delete the MCP API key and the client config entries.
- Delete any dashboard or rule saved from chat.
- Delete the System package policy from the agent policy if you added it.
- Anything saved in Streams stays until the project is destroyed; `terraform destroy` removes it with the project.

## 9. Sources

- https://www.elastic.co/docs/solutions/security/ai/agent-builder/agent-builder
- https://www.elastic.co/docs/solutions/security/ai/agent-builder/skills-use-cases
- https://www.elastic.co/docs/solutions/security/get-started/ingest-data-to-elastic-security
- https://www.elastic.co/docs/explore-analyze/ai-features/agent-builder/mcp-server
- https://www.elastic.co/docs/explore-analyze/ai-features/agent-builder/mcp-server-api-keys
- https://www.elastic.co/docs/explore-analyze/ai-features/agent-builder/agent-builder-dashboards-and-visualizations
- https://www.elastic.co/docs/solutions/observability/streams/parse-and-process
- https://www.elastic.co/docs/deploy-manage/app-connections/connect-mcp-host
