"""Shared validation for Certificate Manager output and read-only queries."""

import json
import re
import subprocess


RESOURCE = re.compile(r"projects/([^/]+)/locations/global/(dnsAuthorizations|certificates)/([^/]+)")
DNS_LABEL = re.compile(r"[A-Za-z0-9_-]{1,63}")


def dns_name(value):
    if not isinstance(value, str) or not value.endswith(".") or len(value) > 254:
        raise ValueError("Expected an absolute DNS name ending in a dot")
    labels = value[:-1].split(".")
    if not labels or any(not DNS_LABEL.fullmatch(label) for label in labels):
        raise ValueError("Invalid DNS name in certificate output")
    return value.lower()


def resource_id(value, kind):
    match = RESOURCE.fullmatch(value) if isinstance(value, str) else None
    if not match or match.group(2) != kind:
        raise ValueError(f"Invalid global {kind} resource ID")
    return match.group(1)


def read_output(path, dns_only):
    output = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(output, dict):
        raise ValueError("Certificate output must be an object")
    authorization = output.get("authorization_id")
    project = resource_id(authorization, "dnsAuthorizations")
    certificate = output.get("certificate_id")
    if not dns_only:
        if resource_id(certificate, "certificates") != project:
            raise ValueError("Certificate and authorization projects do not match")
    domains = output.get("domains")
    if not isinstance(domains, list) or len(domains) != 2 or not all(isinstance(item, str) for item in domains):
        raise ValueError("Expected apex and wildcard certificate domains")
    apex = dns_name(domains[0] + ".")
    if domains[1].lower() != "*." + apex[:-1]:
        raise ValueError("Certificate domains do not match the apex and wildcard")
    record = output.get("dns_record")
    if not isinstance(record, dict) or record.get("type") != "CNAME":
        raise ValueError("Expected a CNAME DNS authorization record")
    name = dns_name(record.get("name"))
    data = dns_name(record.get("data"))
    if not name.endswith("." + apex):
        raise ValueError("Authorization record is outside the certificate domain")
    return authorization, certificate, domains, name, data


def command(args):
    result = subprocess.run(args, text=True, capture_output=True, check=True, timeout=30)
    return result.stdout


def describe(kind, resource):
    response = json.loads(command([
        "gcloud", "certificate-manager", kind, "describe", resource,
        "--location=global", "--format=json", "--quiet",
    ]))
    if not isinstance(response, dict) or response.get("name") != resource:
        raise ValueError(f"Unexpected {kind} response identity")
    return response


def check_authorization(resource, domains, name, data):
    response = describe("dns-authorizations", resource)
    record = response.get("dnsResourceRecord")
    domain = response.get("domain")
    if (not isinstance(domain, str) or domain.lower() != domains[0].lower()
            or not isinstance(record, dict) or record.get("type") != "CNAME"
            or dns_name(record.get("name")) != name or dns_name(record.get("data")) != data):
        raise ValueError("Live DNS authorization does not match the Terraform output")
