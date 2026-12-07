# Demo PromQL queries

Data stream: `metrics-bank.prometheus-default` (pattern `metrics-bank.prometheus-*`). Machine-readable copy: `promql-queries.json`.

The `PROMQL` ES|QL source command IS documented and GA on Elastic Cloud Serverless:
https://www.elastic.co/docs/reference/query-languages/esql/commands/promql

How to use in Discover (ES|QL mode): paste the query, leave start/end off so the date picker applies. Outside Kibana add `start="..." end="..."` (RFC 3339 or unix seconds; date math such as `now-1h` is not supported).

Metric and label names follow the Prometheus remote write mapping: `__name__` becomes the field `metrics.<name>` and labels become `labels.*` dimensions. Counters (`_total`, `_bucket`, `_sum`, `_count`) are mapped as counters. These queries are unverified against live data.

## 1. Payments p99 latency

```
// Payments p99 latency
// 99th percentile request time for payments, from the histogram buckets.
PROMQL index=metrics-bank.prometheus-* scrape_interval=15s
  payments_p99=(histogram_quantile(0.99, sum by (le) (rate(bank_request_duration_seconds_bucket{service="payments"}))))
```

Fallback (logs, ES|QL):
```
// Payments p99 latency from the logs
// Same p99, calculated from the application logs.
FROM logs.ecs.bank | WHERE service.name == "payments"
| STATS p99_seconds = PERCENTILE(event.duration, 99) / 1000000000.0 BY minute = BUCKET(@timestamp, 1 minute)
```

## 2. Error ratio per service

```
// Error ratio per service
// Share of requests returning 5xx, per service.
PROMQL index=metrics-bank.prometheus-* scrape_interval=15s
  error_ratio=(sum by (service) (rate(bank_http_requests_total{code=~"5.."})) / sum by (service) (rate(bank_http_requests_total)))
```

Both operands are aggregated by `service`: dividing two unaggregated counters stored as separate series is not supported yet.

## 3. Request rate per service

```
// Request rate per service
// Requests per second, per service.
PROMQL index=metrics-bank.prometheus-* scrape_interval=15s
  req_rate=(sum by (service) (rate(bank_http_requests_total)))
```

## 4. Node CPU

```
// Host CPU
// Percentage of CPU time not idle, averaged across cores.
PROMQL index=metrics-bank.prometheus-* scrape_interval=15s
  cpu_pct=(100 * (1 - avg(rate(node_cpu_seconds_total{mode="idle"}))))
```

## Queries to write live, then show on the dashboard

Sections 5 to 11 build up from one query to the pieces on the "Bank Prometheus Overview" dashboard. Each ran against the live demo data on 2026-12-02. Paste them into Discover in ES|QL mode.

## 5. p99 latency by service

Add `service` to the `by` clause and every service gets its own line. The fault pulls payments away from the rest.

```
// p99 latency by service
// One p99 line per service.
PROMQL index=metrics-bank.prometheus-* scrape_interval=15s
  p99=(histogram_quantile(0.99, sum by (le, service) (rate(bank_request_duration_seconds_bucket))))
```

## 6. Payments p50, p95 and p99 together

One query returns one named result, so this is three queries, each a line layer in the same chart. Replace the quantile and the name.

```
// Payments median latency
// p50 for payments. Repeat with 0.95 and 0.99 for p95 and p99.
PROMQL index=metrics-bank.prometheus-* scrape_interval=15s
  p50=(histogram_quantile(0.5, sum by (le) (rate(bank_request_duration_seconds_bucket{service="payments"}))))
```

Use 0.95 for `p95` and 0.99 for `p99`. A single query with several named results is rejected.

## 7. The fault marker

`bank_fault_active` is a gauge the demo sets to 1 while the fault runs. Chart it as an area under the latency to show cause and effect.

```
// Fault marker
// 1 while the injected fault is on, 0 otherwise.
PROMQL index=metrics-bank.prometheus-* scrape_interval=15s
  fault=(max(bank_fault_active))
```

## 8. Latency heatmap

Keep `le` as the grouping and chart it as a heatmap, with step on X, `le` on Y and the rate as colour. The buckets are cumulative, so each cell is the rate of requests at or below that latency.

```
// Latency heatmap
// Request rate in each latency bucket, payments only.
PROMQL index=metrics-bank.prometheus-* scrape_interval=15s
  buckets=(sum by (le) (rate(bank_request_duration_seconds_bucket{service="payments",le!="+Inf"})))
```

## 9. PromQL piped into ES|QL: error budget burn

The PROMQL result is an ES|QL table, so pipe it on. Burn rate is the error ratio divided by the 1% error budget.

```
// Error budget burn rate
// Error ratio as a multiple of the 1% error budget.
PROMQL index=metrics-bank.prometheus-* scrape_interval=15s
  error_ratio=(sum by (service) (rate(bank_http_requests_total{code=~"5.."})) / sum by (service) (rate(bank_http_requests_total)))
| EVAL burn_rate = error_ratio / 0.01
```

## 10. Join with the owning team

Add a lookup join to a small index of owners and criticality. `scripts/configure-observability.sh` creates and fills `bank-service-owners` (lookup mode: service, team, tier). Services with no 5xx responses have no error series, so only the affected service appears.

```
// Peak burn with owning team
// Highest burn per service, joined to its owner.
PROMQL index=metrics-bank.prometheus-* scrape_interval=15s
  error_ratio=(sum by (service) (rate(bank_http_requests_total{code=~"5.."})) / sum by (service) (rate(bank_http_requests_total)))
| EVAL burn_rate = error_ratio / 0.01
| STATS peak_burn = MAX(burn_rate) BY service
| LOOKUP JOIN bank-service-owners ON service
| SORT peak_burn DESC
| KEEP service, team, tier, peak_burn
```

## 11. Slowest services right now, and the logs behind them

`time=?_tend` makes the PromQL query an instant query at the end of the time picker, so `topk` returns the current top three.

```
// Slowest services right now
// Top 3 services by p99 at the end of the time range.
PROMQL index=metrics-bank.prometheus-* scrape_interval=15s time=?_tend
  worst=(topk(3, histogram_quantile(0.99, sum by (le, service) (rate(bank_request_duration_seconds_bucket)))))
| SORT worst DESC
| KEEP service, worst
```

Then switch to the logs for the same window to see what the affected service is reporting:

```
// Top error messages from the logs
// Most frequent error and warning messages in the time range.
FROM logs.ecs.bank
| WHERE @timestamp > ?_tstart AND @timestamp <= ?_tend AND log.level IN ("error", "warn", "ERROR", "WARN")
| STATS events = COUNT(*) BY service.name, message
| SORT events DESC
| LIMIT 5
```

`?_tstart` and `?_tend` follow the time picker. Not tested in Discover: the dashboard panels use them, and the queries above were run with a fixed `start` and `end` instead.

The dashboard also has three metric tiles: overall 5xx ratio (`sum(rate(bank_http_requests_total{code=~"5.."})) / sum(rate(bank_http_requests_total))`), total request rate (`sum(rate(bank_http_requests_total))`) and Prometheus targets up (`sum(up)`), each with `time=?_tend`.

## Prometheus-compatible HTTP API fallback

Confirmed endpoint: `GET /_prometheus/{index}/api/v1/query_range` (also POST) with `query`, `start`, `end`, `step`.
Example:
```
GET /_prometheus/metrics-bank.prometheus-*/api/v1/query_range?query=sum+by+(service)+(rate(bank_http_requests_total[1m]))&start=2026-11-30T10:00:00Z&end=2026-11-30T11:00:00Z&step=30s
```

## TS command fallback

`TS metrics-bank.prometheus-* | STATS req_rate = SUM(RATE(metrics.bank_http_requests_total)) BY service = labels.service, bucket = TBUCKET(1 minute)` (field names and TBUCKET unverified; see JSON for each query).
