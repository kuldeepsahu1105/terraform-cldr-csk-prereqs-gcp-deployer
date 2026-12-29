# Changelog

Notable changes to this project are recorded here.

## Unreleased

### Added

- Added `make help` and `make man [TOPIC=...]`, a man-style operator manual (`docs/MANUAL.md`).
- Added optional Filestore NFS support, Cloud DNS child-zone delegation, and a dry-run-first Cloud DNS CNAME synchronization helper.
- Added deployment guidance for Terraform automation, Google Cloud Console, and `gcloud`.
- Added a Cloudera Cloud Factory Shared VPC guide covering host/service project boundaries, IAM scopes, JSON-key handoff, and Filestore connectivity.

### Changed

- CCF public parent delegation defaults to Route 53 with explicit credentials; Cloud DNS remains an alternative. Existing manual or separately managed delegations must opt out before upgrading; see the README.
- Terraform 1.9 or later is required for cross-variable delegation validation.
- Default CCF zone DNS names now use `<prefix>.<dns_base_domain>` instead of `ccfgcp.<prefix>.<dns_base_domain>`. Existing zones require a reviewed replacement and DNS migration; see the README.
- Added Filestore connection-mode configuration for Shared VPC service-project deployments using Private Services Access; enable the Service Networking API when Filestore is selected.
- Updated Filestore share names to use valid Basic-tier characters and length.
- Enabled the IAP API automatically when both the bastion and IAP SSH are enabled.

### Security and operations

- Rejected unrestricted `/0` ingress and NFS export CIDRs, including subnet-derived and non-canonical ranges; egress is unchanged.
- Pinned bastion Python dependencies and verify wheel hashes for Debian 12 amd64 and arm64; see the [security audit notes](docs/README-full-reference.md#security-audit-notes).
- Kept host-project, billing-account, and folder IAM grants outside the deployer; document them for their respective administrators rather than applying broad roles automatically.
- Documented that the current CCF Google credential flow expects the raw service-account JSON key, while the Terraform credential bundle is a wrapper.
- Documented the mismatch between the supplied Cloudera Filestore PSC requirement and Google's Basic-tier connectivity support; the implementation uses Basic with Private Services Access for Shared VPC.
