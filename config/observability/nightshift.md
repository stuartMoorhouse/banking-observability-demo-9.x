# NightShift on the Observability project

Source: https://www.elastic.co/docs/solutions/observability/nightshift/get-started , .../settings , .../detection/sources . NightShift is Tech Preview. No configuration API is documented, so there is no `nightshift.json`: every step below is a UI step.

## Requirements

- Observability Serverless project, Complete tier, default Kibana space only (Tech Preview).
- Admin role (predefined Admin can enable NightShift and detection). Changing run limits needs `nightshift: All` and Manage engines in all spaces; the Detections tab also needs Advanced Settings: All.
- Recent logs in the project. Detection reads logs only (this project or CPS-linked projects). The bank logs are `logs.ecs.bank`.
- No LLM connector needed: it uses the Elastic Inference Service.

## Steps (UI)

1. Kibana > nightshift (navigation menu or global search) > **Enable Elastic nightshift** (admin only).
2. Add data: the **Local Elasticsearch** connector is created automatically and reads `logs-*`, `metrics-*` and `traces-*`, which covers `logs.ecs.bank` and `metrics-bank.prometheus-default`. Select **Proceed**. No External connector is needed.
3. GitHub: select **Skip this step**. Slack is not required.
4. Optional first investigation: pick a suggestion, or use **Ask your own question**: "Why is payments latency up?".
5. Detections > **Select data sources to analyze**. Keep **All logs (FROM logs\*)**, or create a narrower source (Sources > Create source):
   ```
   FROM logs.ecs.bank
   ```
   Source rules: starts with FROM or TS, only WHERE commands after it, one kind of data (a query mixing `logs-*` and `my-app-*` is rejected). To watch only the payments platform:
   ```
   FROM logs.ecs.bank
   | WHERE service.name IN ("payments", "accounts", "card-auth", "fraud-check")
   ```
   Each source is learned separately; cost grows with the number of sources, so use one.
6. **Enable detection**. The Detection engine badge shows **Monitoring**.
7. Optional automation: Automations > Create automation > Trigger **Alert triggered** > rule "Payments latency or error ratio breach" > Save and enable. Daily limits apply.

## Settings and limits (Settings > Detections / Investigations)

| Setting | Default | Demo guidance |
|---|---|---|
| Detection interval | 10 min | leave |
| Target coverage | 30 min | leave |
| Discovery daily limit | 15 | leave; resets midnight UTC |
| KI extraction daily limit | 3 | leave |
| Continuous KI onboarding interval | 12 h | leave |
| Investigation daily limits | 5 automatic, 5 manual, 10 total | leave |

Model: fixed (Elastic Managed LLM via EIS); no custom LLM can be chosen in Tech Preview.

## Warm-up and timing

- First signals appear 40 minutes to about 2.5 hours after enabling detection while rules warm up; after that a new problem takes about 10 to 30 minutes to detect.
- Enable NightShift and detection as soon as logs flow (at least 3 hours before the demo). Let the system run healthy (baseline traffic from loadgen) so it learns "normal", then inject the payments fault (`scripts` fault injection: latency or errors) and keep it on long enough for detection (30+ minutes). A quiet system can stay at zero significant events.

## Verify a detection

1. nightshift > Detections: engine shows Monitoring; Sources list shows a green check and non-zero Events for the source; KI Queries and KI Features counts above zero after onboarding (use **Onboard source** to learn now).
2. Run **Find significant events** to trigger discovery without waiting for the schedule.
3. After fault injection, a significant event referencing the payments service (error spike or latency/error messages such as "simulated fault: upstream processor unavailable") appears on the Detections page. Select it > **Investigate**, review the hypothesis tree and proposed actions (Mark as applied or Decline).
4. ES|QL sanity check that the data detection reads exists:
   ```
   FROM logs.ecs.bank | STATS count = COUNT(*), errors = COUNT(*) WHERE http.response.status_code >= 500 BY service.name
   ```

## Not available by API (UI only)

Enable NightShift, connector selection, enabling detection, creating sources, automations, limits, Slack. Do not script these; `scripts/` should print this checklist.

## Known limits

Default space only, logs-only detection, no custom LLM, Tech Preview behaviour may change. See https://www.elastic.co/docs/solutions/observability/nightshift/known-issues .
