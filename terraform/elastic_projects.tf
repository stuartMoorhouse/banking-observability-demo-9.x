resource "random_string" "suffix" {
  length  = 5
  special = false
  upper   = false
}

# Observability Serverless project. NightShift requires the Complete tier; product_tier is an
# optional+computed string attribute on ec_observability_project (default is "complete",
# set explicitly here). Verified with `terraform providers schema -json` (elastic/ec 0.15.x).
resource "ec_observability_project" "demo" {
  name         = "${var.prefix}-obs-${random_string.suffix.result}"
  region_id    = var.ec_region_id
  product_tier = "complete"

  depends_on = [null_resource.preflight_ec]
}

# Security Serverless project (AlertZero + Elastic Defend), as in alert-zero-demo.
resource "ec_security_project" "demo" {
  name      = "${var.prefix}-sec-${random_string.suffix.result}"
  region_id = var.ec_region_id
  product_types = [
    {
      product_line = "security"
      product_tier = "complete"
    },
    {
      product_line = "endpoint"
      product_tier = "complete"
    },
  ]

  depends_on = [null_resource.preflight_ec]
}
