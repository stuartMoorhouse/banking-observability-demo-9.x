# Terraform-owned connection details for scripts/. State flags live in shared/env.json, which
# Terraform never writes. Schema is relied on by scripts/; do not change keys.
resource "local_sensitive_file" "infra_json" {
  filename        = "${path.module}/../shared/infra.json"
  file_permission = "0600"

  content = jsonencode({
    region = var.region
    observability = {
      project_id        = ec_observability_project.demo.id
      elasticsearch_url = ec_observability_project.demo.endpoints.elasticsearch
      kibana_url        = ec_observability_project.demo.endpoints.kibana
      fleet_url         = local.obs_fleet_url
      username          = ec_observability_project.demo.credentials.username
      password          = ec_observability_project.demo.credentials.password
      agent_policy_id   = local.obs_agent_policy_id
    }
    security = {
      project_id        = ec_security_project.demo.id
      elasticsearch_url = ec_security_project.demo.endpoints.elasticsearch
      kibana_url        = ec_security_project.demo.endpoints.kibana
      fleet_url         = local.sec_fleet_url
      username          = ec_security_project.demo.credentials.username
      password          = ec_security_project.demo.credentials.password
      agent_policy_id   = local.sec_agent_policy_id
    }
    host_a = {
      instance_id = aws_instance.host_a.id
      private_ip  = aws_instance.host_a.private_ip
      public_ip   = aws_instance.host_a.public_ip
    }
    host_b = {
      instance_id = aws_instance.host_b.id
      private_ip  = aws_instance.host_b.private_ip
      public_ip   = aws_instance.host_b.public_ip
    }
    s3_bucket = aws_s3_bucket.bundle.id
  })
}
