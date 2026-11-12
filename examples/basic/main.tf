# Office-hours auto-stop for a startup's development account in Mumbai.
# Tag any EC2 or RDS instance AutoStop=true to opt it in.
locals {
  project     = "acme"
  environment = "development"
  owner       = "platform@acme.example"
}

provider "aws" {
  region = "ap-south-1"

  default_tags {
    tags = {
      Project     = local.project
      Environment = local.environment
      Owner       = local.owner
      CostCentre  = "engineering"
      ManagedBy   = "terraform"
    }
  }
}

module "autostop" {
  source = "../.."
  # After publishing: source = "github.com/Cover-Ops/terraform-aws-nonprod-autostop?ref=v0.2.0"

  project      = local.project
  environment  = local.environment
  owner        = local.owner
  alert_emails = [local.owner]
}
