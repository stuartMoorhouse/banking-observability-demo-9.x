# API key for the EDOT Python SDKs on host A to send traces to the Managed OTLP endpoint of the
# Observability project. The endpoint validates APM application privileges only: event:write on apm,
# no index-level privileges (see Elastic docs, "Elastic Cloud Managed OTLP Endpoint").
provider "elasticstack" {
  elasticsearch {
    endpoints = [ec_observability_project.demo.endpoints.elasticsearch]
    username  = ec_observability_project.demo.credentials.username
    password  = ec_observability_project.demo.credentials.password
  }
}

resource "elasticstack_elasticsearch_security_api_key" "otlp_writer" {
  name = "${var.prefix}-edot-otlp-writer"
  role_descriptors = jsonencode({
    otlp_writer = {
      applications = [{
        application = "apm"
        resources   = ["*"]
        privileges  = ["event:write"]
      }]
    }
  })
}
