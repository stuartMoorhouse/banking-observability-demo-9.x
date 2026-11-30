variable "region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "prefix" {
  description = "Resource name prefix"
  type        = string
  default     = "bank-demo"
}

variable "aws_profile" {
  description = "AWS CLI profile (company account 461485115270)"
  type        = string
  default     = "company"
}

variable "aws_tags" {
  description = "Org-mandated tags applied to all AWS resources (SCP requires division, org, team, project; keep-until is the teardown date)"
  type        = map(string)

  validation {
    condition     = alltrue([for k in ["division", "org", "team", "project", "keep-until"] : contains(keys(var.aws_tags), k)])
    error_message = "aws_tags must include division, org, team, project and keep-until."
  }
}

variable "ec_region_id" {
  description = "Elastic Cloud region for both Serverless projects"
  type        = string
  default     = "aws-us-east-1"
}

variable "host_a_instance_type" {
  description = "Host A (Observability workload). t4g.medium (4 GiB) because it runs Docker, Prometheus, node_exporter, 4 Python services, a load generator and Elastic Agent; 2 GiB is too tight. ARM64 required."
  type        = string
  default     = "t4g.medium"
}

variable "host_b_instance_type" {
  description = "Host B (Security, Elastic Agent + Defend). ARM64 required."
  type        = string
  default     = "t4g.small"
}

variable "elastic_agent_version" {
  description = "Elastic Agent version installed on both hosts (artifact existence verified for 9.4.x and 9.5.0). Serverless accepts recent agents."
  type        = string
  default     = "9.4.2"
}

variable "prometheus_dataset" {
  description = "Dataset used in the remote write URL; samples land in metrics-<dataset>.prometheus-<namespace>"
  type        = string
  default     = "bank"
}

variable "prometheus_namespace" {
  description = "Namespace used in the remote write URL"
  type        = string
  default     = "default"
}
