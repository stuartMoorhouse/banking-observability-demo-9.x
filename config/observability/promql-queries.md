# Demo PromQL queries

Data stream: `metrics-bank.prometheus-default` (pattern `metrics-bank.prometheus-*`). Machine-readable copy: `promql-queries.json`.

The `PROMQL` ES|QL source command IS documented and GA on Elastic Cloud Serverless:
https://www.elastic.co/docs/reference/query-languages/esql/commands/promql

How to use in Discover (ES|QL mode): paste the query, leave start/end off so the date picker applies. Outside Kibana add `start="..." end="..."` (RFC 3339 or unix seconds; date math such as `now-1h` is not supported).

Metric and label names follow the Prometheus remote write mapping: `__name__` becomes the field `metrics.<name>` and labels become `labels.*` dimensions. Counters (`_total`, `_bucket`, `_sum`, `_count`) are mapped as counters. These queries are unverified against live data.

## 1. Payments p99 latency

```
PROMQL index=metrics-bank.prometheus-* scrape_interval=15s
  payments_p99=(histogram_quantile(0.99, sum by (le) (rate(bank_request_duration_seconds_bucket{service="payments"}))))
```

Fallback (logs, ES|QL):
```
FROM logs.ecs.bank | WHERE service.name == "payments"
| STATS p99_seconds = PERCENTILE(event.duration, 99) / 1000000000.0 BY minute = BUCKET(@timestamp, 1 minute)
```

## 2. Error ratio per service

```
PROMQL index=metrics-bank.prometheus-* scrape_interval=15s
  error_ratio=(sum by (service) (rate(bank_http_requests_total{code=~"5.."})) / sum by (service) (rate(bank_http_requests_total)))
```

Both operands are aggregated by `service`: dividing two unaggregated counters stored as separate series is not supported yet.

## 3. Request rate per service

```
PROMQL index=metrics-bank.prometheus-* scrape_interval=15s
  req_rate=(sum by (service) (rate(bank_http_requests_total)))
```

## 4. Node CPU

```
PROMQL index=metrics-bank.prometheus-* scrape_interval=15s
  cpu_pct=(100 * (1 - avg(rate(node_cpu_seconds_total{mode="idle"}))))
```

## Prometheus-compatible HTTP API fallback

Confirmed endpoint: `GET /_prometheus/{index}/api/v1/query_range` (also POST) with `query`, `start`, `end`, `step`.
Example:
```
GET /_prometheus/metrics-bank.prometheus-*/api/v1/query_range?query=sum+by+(service)+(rate(bank_http_requests_total[1m]))&start=2026-11-30T10:00:00Z&end=2026-11-30T11:00:00Z&step=30s
```

## TS command fallback

`TS metrics-bank.prometheus-* | STATS req_rate = SUM(RATE(metrics.bank_http_requests_total)) BY service = labels.service, bucket = TBUCKET(1 minute)` (field names and TBUCKET unverified; see JSON for each query).
