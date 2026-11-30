# Preflight checks run at apply time (before anything is created). Read-only / dry-run only.
resource "null_resource" "preflight_ec" {
  provisioner "local-exec" {
    command = "${path.module}/scripts/check-ec-api-key.sh"
  }
}

resource "null_resource" "preflight_aws" {
  triggers = {
    region  = var.region
    profile = var.aws_profile
  }

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    command     = <<-SCRIPT
      set -euo pipefail
      REGION="${var.region}"
      PROFILE_ARG="--profile ${var.aws_profile}"

      echo "==> AWS preflight: region=$REGION"
      ACCOUNT=$(aws sts get-caller-identity $PROFILE_ARG --query Account --output text)
      if [ "$ACCOUNT" != "461485115270" ]; then
        echo "ERROR: AWS account is $ACCOUNT, expected 461485115270 (profile ${var.aws_profile})"
        exit 1
      fi

      # The SCP checks mandatory tags on the volume at RunInstances time, so the dry run
      # passes the same TagSpecifications and encrypted root volume Terraform will send.
      TAG_SPECS='ResourceType=volume,Tags=[{Key=division,Value=${var.aws_tags["division"]}},{Key=org,Value=${var.aws_tags["org"]}},{Key=team,Value=${var.aws_tags["team"]}},{Key=project,Value=${var.aws_tags["project"]}},{Key=keep-until,Value=${var.aws_tags["keep-until"]}}]'
      output=$(aws ec2 run-instances $PROFILE_ARG --region "$REGION" \
        --image-id ami-00000000 --instance-type t4g.small --count 1 \
        --block-device-mappings '[{"DeviceName":"/dev/sda1","Ebs":{"Encrypted":true,"VolumeType":"gp3"}}]' \
        --tag-specifications "$TAG_SPECS" \
        --dry-run 2>&1 || true)

      if echo "$output" | grep -q "UnauthorizedOperation"; then
        echo "ERROR: SCP blocks ec2:RunInstances in $REGION (check region and required volume tags)"
        echo "$output"
        exit 1
      elif echo "$output" | grep -qE "DryRunOperation|InvalidAMIID"; then
        echo "    OK: ec2:RunInstances with org tags is permitted"
      else
        echo "ERROR: Unexpected response from dry-run RunInstances:"
        echo "$output"
        exit 1
      fi
      echo "==> Preflight passed"
    SCRIPT
  }
}
