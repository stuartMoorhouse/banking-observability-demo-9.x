data "aws_availability_zones" "available" {
  state = "available"
}

# The company AWS account's SCP denies ec2:CreateVpc, so the demo uses the default VPC and a
# default subnet. No GuardDuty cleanup provisioner is needed because no VPC is created.
data "aws_vpc" "default" {
  default = true
}

data "aws_subnet" "default" {
  vpc_id            = data.aws_vpc.default.id
  availability_zone = data.aws_availability_zones.available.names[0]
  default_for_az    = true
}

# No ingress at all. Access is via SSM; hosts only need egress.
resource "aws_security_group" "host" {
  name_prefix = "${var.prefix}-host-"
  description = "Demo hosts: no ingress, egress only"
  vpc_id      = data.aws_vpc.default.id

  egress {
    description = "All outbound (Fleet, Elasticsearch, SSM, S3, package repos)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"] #checkov:skip=CKV_AWS_382:Demo hosts need outbound to Elastic Cloud, SSM, S3 and apt
  }

  lifecycle {
    create_before_destroy = true
  }

  tags = { Name = "${var.prefix}-host-sg" }
}
