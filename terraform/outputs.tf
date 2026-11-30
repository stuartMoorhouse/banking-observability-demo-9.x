output "observability_kibana_url" {
  value = ec_observability_project.demo.endpoints.kibana
}

output "observability_elasticsearch_url" {
  value = ec_observability_project.demo.endpoints.elasticsearch
}

output "observability_fleet_url" {
  value = local.obs_fleet_url
}

output "observability_project_id" {
  value = ec_observability_project.demo.id
}

output "security_kibana_url" {
  value = ec_security_project.demo.endpoints.kibana
}

output "security_elasticsearch_url" {
  value = ec_security_project.demo.endpoints.elasticsearch
}

output "security_fleet_url" {
  value = local.sec_fleet_url
}

output "security_project_id" {
  value = ec_security_project.demo.id
}

output "host_a_instance_id" {
  value = aws_instance.host_a.id
}

output "host_a_public_ip" {
  value = aws_instance.host_a.public_ip
}

output "host_b_instance_id" {
  value = aws_instance.host_b.id
}

output "host_b_public_ip" {
  value = aws_instance.host_b.public_ip
}

output "s3_bucket" {
  value = aws_s3_bucket.bundle.id
}

output "ssm_access" {
  value = {
    host_a = "aws ssm start-session --target ${aws_instance.host_a.id} --profile ${var.aws_profile} --region ${var.region}"
    host_b = "aws ssm start-session --target ${aws_instance.host_b.id} --profile ${var.aws_profile} --region ${var.region}"
  }
}

output "observability_username" {
  value     = ec_observability_project.demo.credentials.username
  sensitive = true
}

output "observability_password" {
  value     = ec_observability_project.demo.credentials.password
  sensitive = true
}

output "security_username" {
  value     = ec_security_project.demo.credentials.username
  sensitive = true
}

output "security_password" {
  value     = ec_security_project.demo.credentials.password
  sensitive = true
}

output "observability_enrollment_token" {
  value     = local.obs_enrollment_token
  sensitive = true
}

output "security_enrollment_token" {
  value     = local.sec_enrollment_token
  sensitive = true
}
