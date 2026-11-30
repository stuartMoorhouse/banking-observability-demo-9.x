data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-arm64-server-*"]
  }

  filter {
    name   = "architecture"
    values = ["arm64"]
  }
}

data "aws_iam_policy_document" "assume_ec2" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

# ---- Host A (Observability workload) IAM: SSM + read-only access to the bundle bucket ----
resource "aws_iam_role" "host_a" {
  name_prefix        = "${var.prefix}-host-a-"
  assume_role_policy = data.aws_iam_policy_document.assume_ec2.json
}

resource "aws_iam_role_policy_attachment" "host_a_ssm" {
  role       = aws_iam_role.host_a.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "host_a_s3" {
  statement {
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.bundle.arn}/*"]
  }
  statement {
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.bundle.arn]
  }
}

resource "aws_iam_role_policy" "host_a_s3" {
  name_prefix = "${var.prefix}-bundle-read-"
  role        = aws_iam_role.host_a.id
  policy      = data.aws_iam_policy_document.host_a_s3.json
}

resource "aws_iam_instance_profile" "host_a" {
  name_prefix = "${var.prefix}-host-a-"
  role        = aws_iam_role.host_a.name
}

# ---- Host B (Security) IAM: SSM only ----
resource "aws_iam_role" "host_b" {
  name_prefix        = "${var.prefix}-host-b-"
  assume_role_policy = data.aws_iam_policy_document.assume_ec2.json
}

resource "aws_iam_role_policy_attachment" "host_b_ssm" {
  role       = aws_iam_role.host_b.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "host_b" {
  name_prefix = "${var.prefix}-host-b-"
  role        = aws_iam_role.host_b.name
}

# ---- Instances ----
locals {
  host_a_user_data = templatefile("${path.module}/userdata_host_a.sh.tftpl", {
    fleet_url             = local.obs_fleet_url
    enrollment_token      = local.obs_enrollment_token
    elastic_agent_version = var.elastic_agent_version
    s3_bucket             = aws_s3_bucket.bundle.id
    region                = var.region
  })

  host_b_user_data = templatefile("${path.module}/userdata_host_b.sh.tftpl", {
    fleet_url             = local.sec_fleet_url
    enrollment_token      = local.sec_enrollment_token
    elastic_agent_version = var.elastic_agent_version
  })
}

resource "aws_instance" "host_a" {
  ami                         = data.aws_ami.ubuntu.id
  instance_type               = var.host_a_instance_type
  subnet_id                   = data.aws_subnet.default.id
  vpc_security_group_ids      = [aws_security_group.host.id]
  iam_instance_profile        = aws_iam_instance_profile.host_a.name
  associate_public_ip_address = true #checkov:skip=CKV_AWS_88:Public IP required for egress without NAT
  monitoring                  = true
  ebs_optimized               = true

  # Contains the Fleet enrollment token, so never printed.
  user_data                   = local.host_a_user_data
  user_data_replace_on_change = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2 # containers (none use IMDS) and the aws cli on the host
  }

  # volume_tags puts the org tags in the RunInstances TagSpecification for the volume,
  # which the SCP checks at creation time.
  volume_tags = merge(var.aws_tags, { Name = "${var.prefix}-host-a-root" })

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
    volume_size = 30
  }

  tags = { Name = "${var.prefix}-host-a-observability" }

  depends_on = [
    null_resource.preflight_aws,
    aws_s3_object.host_a_bundle,
    aws_s3_object.host_a_env,
    aws_iam_role_policy.host_a_s3,
  ]
}

resource "aws_instance" "host_b" {
  ami                         = data.aws_ami.ubuntu.id
  instance_type               = var.host_b_instance_type
  subnet_id                   = data.aws_subnet.default.id
  vpc_security_group_ids      = [aws_security_group.host.id]
  iam_instance_profile        = aws_iam_instance_profile.host_b.name
  associate_public_ip_address = true #checkov:skip=CKV_AWS_88:Public IP required for egress without NAT
  monitoring                  = true
  ebs_optimized               = true

  user_data                   = local.host_b_user_data
  user_data_replace_on_change = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  volume_tags = merge(var.aws_tags, { Name = "${var.prefix}-host-b-root" })

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
    volume_size = 20
  }

  tags = { Name = "${var.prefix}-host-b-security" }

  depends_on = [null_resource.preflight_aws]
}
