# Private bucket carrying the Host A application bundle and its rendered environment file.
resource "aws_s3_bucket" "bundle" {
  #checkov:skip=CKV_AWS_18:Access logging not needed for a short-lived demo bucket
  #checkov:skip=CKV_AWS_144:Cross-region replication not needed for a demo
  #checkov:skip=CKV2_AWS_61:Lifecycle not needed; bucket is destroyed with the demo
  #checkov:skip=CKV2_AWS_62:Event notifications not needed
  #checkov:skip=CKV_AWS_145:SSE-S3 (AES256) is sufficient; no KMS key for a demo
  #checkov:skip=CKV_AWS_21:Versioning not needed; objects are rebuilt by Terraform
  bucket_prefix = "${var.prefix}-bundle-"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "bundle" {
  bucket                  = aws_s3_bucket.bundle.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "bundle" {
  bucket = aws_s3_bucket.bundle.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Zip of config/host-a (docker-compose.yml, prometheus.yml.tmpl, bank_services/, loadgen/, ...).
data "archive_file" "host_a_bundle" {
  type        = "zip"
  source_dir  = "${path.module}/../config/host-a"
  output_path = "${path.module}/.build/host-a-bundle.zip"
}

resource "aws_s3_object" "host_a_bundle" {
  bucket = aws_s3_bucket.bundle.id
  key    = "host-a-bundle.zip"
  source = data.archive_file.host_a_bundle.output_path
  etag   = data.archive_file.host_a_bundle.output_md5

  depends_on = [aws_s3_bucket_public_access_block.bundle]
}

# Environment for Host A: Prometheus remote write target and credentials for the Observability
# project. Kept out of user-data; stored in the encrypted private bucket and fetched with the
# instance role. Sourced by user-data, then used to render prometheus.yml and the compose .env.
#
# Remote write (verified in Elastic docs, Nov 2026):
#   Direct Elasticsearch endpoint: POST {es_url}/_prometheus/metrics/{dataset}/{namespace}/api/v1/write
#   (protobuf WriteRequest, snappy; samples go to metrics-{dataset}.prometheus-{namespace}).
#   Needs create_doc + auto_configure index privileges; auth is Elasticsearch credentials or
#   an ES API key (Prometheus basic_auth is used here with the project admin user).
#   The docs recommend the Managed Prometheus Remote Write endpoint on Serverless
#   (/_prometheus/api/v1/write on the project "Prometheus" application endpoint, ApiKey with
#   the apm event:write privilege, label-based routing only); its URL is shown only in the
#   Cloud console and is not exposed by the ec provider, so the direct endpoint is used.
resource "aws_s3_object" "host_a_env" {
  bucket       = aws_s3_bucket.bundle.id
  key          = "host-a.env"
  content_type = "text/plain"
  content = join("\n", [
    "ES_URL='${ec_observability_project.demo.endpoints.elasticsearch}'",
    "ES_REMOTE_WRITE_URL='${ec_observability_project.demo.endpoints.elasticsearch}/_prometheus/metrics/${var.prometheus_dataset}/${var.prometheus_namespace}/api/v1/write'",
    "ES_USERNAME='${ec_observability_project.demo.credentials.username}'",
    "ES_PASSWORD='${ec_observability_project.demo.credentials.password}'",
    "KIBANA_URL='${ec_observability_project.demo.endpoints.kibana}'",
    "SEC_KIBANA_URL='${ec_security_project.demo.endpoints.kibana}'",
    "OTEL_EXPORTER_OTLP_ENDPOINT='${ec_observability_project.demo.endpoints.ingest}'",
    "OTEL_EXPORTER_OTLP_HEADERS='Authorization=ApiKey ${elasticstack_elasticsearch_security_api_key.otlp_writer.encoded}'",
    "",
  ])

  depends_on = [aws_s3_bucket_public_access_block.bundle]
}
