mock_provider "aws" {
  mock_data "aws_route53_zone" {
    defaults = {
      name    = "example.com."
      zone_id = "Z123456789"
    }
  }
}

variables {
  aws_account_id               = "123456789012"
  aws_region                   = "us-east-1"
  parent_zone_id               = "Z123456789"
  child_dns_name               = "ccfgcp.example.example.com."
  name_servers                 = ["ns1.example.net.", "ns2.example.net."]
  confirm_no_existing_ns_or_ds = true
}

run "creates_explicit_delegation" {
  command = plan
  assert {
    condition     = aws_route53_record.delegation.type == "NS" && aws_route53_record.delegation.name == "ccfgcp.example.example.com." && !aws_route53_record.delegation.allow_overwrite && toset(aws_route53_record.delegation.records) == toset(var.name_servers)
    error_message = "Delegation must use the exact child and nameservers without overwriting existing records."
  }
}

run "reject_unconfirmed_existing_records" {
  command = plan
  variables {
    confirm_no_existing_ns_or_ds = false
  }
  expect_failures = [aws_route53_record.delegation]
}

run "reject_wrong_parent" {
  command = plan
  variables {
    child_dns_name = "example.net."
  }
  expect_failures = [aws_route53_record.delegation]
}

run "reject_different_public_parent" {
  command = plan
  override_data {
    target = data.aws_route53_zone.public_parent
    values = {
      zone_id = "ZOTHER"
    }
  }
  expect_failures = [aws_route53_record.delegation]
}
