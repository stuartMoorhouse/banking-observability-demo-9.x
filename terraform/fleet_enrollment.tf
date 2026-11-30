# One Fleet agent policy per project, created/found through the Kibana API.
# Integrations (custom logs, Elastic Defend) are added later by scripts/.
data "external" "fleet_obs" {
  program = ["bash", "${path.module}/scripts/setup-fleet-policy.sh"]

  query = {
    kibana_url  = ec_observability_project.demo.endpoints.kibana
    username    = ec_observability_project.demo.credentials.username
    password    = ec_observability_project.demo.credentials.password
    policy_name = "bank-obs-linux-logs"
    description = "Banking demo Observability host (service logs)"
  }
}

data "external" "fleet_sec" {
  program = ["bash", "${path.module}/scripts/setup-fleet-policy.sh"]

  query = {
    kibana_url  = ec_security_project.demo.endpoints.kibana
    username    = ec_security_project.demo.credentials.username
    password    = ec_security_project.demo.credentials.password
    policy_name = "bank-sec-linux-defend"
    description = "Banking demo Security host (Elastic Defend)"
  }
}

locals {
  obs_fleet_url        = data.external.fleet_obs.result.fleet_url
  obs_enrollment_token = sensitive(data.external.fleet_obs.result.enrollment_token)
  obs_agent_policy_id  = data.external.fleet_obs.result.policy_id

  sec_fleet_url        = data.external.fleet_sec.result.fleet_url
  sec_enrollment_token = sensitive(data.external.fleet_sec.result.enrollment_token)
  sec_agent_policy_id  = data.external.fleet_sec.result.policy_id
}
