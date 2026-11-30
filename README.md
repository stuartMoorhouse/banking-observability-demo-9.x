# Banking Observability Demo (Elastic 9.x)

Demo of Elastic Observability and Security Serverless on AWS for a banking audience: Prometheus metrics queried with the
PromQL command in ES|QL, alert-driven Workflows, Agent Builder, NightShift, and AlertZero. Terraform creates two Serverless
projects and two EC2 hosts.

Prerequisites: `terraform`, `jq`, `curl`, `python3`, AWS CLI (profile `company`), a valid `EC_API_KEY`.

Quick start:

```bash
export EC_API_KEY=... AWS_PROFILE=company && unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
terraform -chdir=terraform init && terraform -chdir=terraform apply
scripts/configure.sh            # then finish the manual UI steps it prints
scripts/run-demo.sh --yes && scripts/validate.sh
```

Full guide: [docs/runbook.md](docs/runbook.md). Teardown: `terraform/scripts/destroy-wrapper.sh`.
