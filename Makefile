SHELL := /usr/bin/env bash

.PHONY: init fmt fmt-check validate dashboard-test test test-cost-report cost-report safety plan apply docs clean

export PREFIX WORKSPACE YAML_CONFIG PLAN_FILE TF INVENTORY PRICES COST_CONFIG BILLING MACHINE_TYPES MACHINE_PRICES COST_REPORT_OUTPUT

.DEFAULT_GOAL := help

.PHONY: help man
help:
	@bash scripts/man.sh

man:
	@bash scripts/man.sh "$(TOPIC)"

init:
	terraform init -backend=false

fmt:
	terraform fmt -recursive

fmt-check:
	terraform fmt -check -recursive

validate: init fmt-check
	terraform validate

dashboard-test:
	python3 dashboards/grafana/validate.py

test-cost-report:
	python3 tests/test_cost_report.py

cost-report:
	@[[ "$${PREFIX:-}" =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$$ ]] || { echo "A safe PREFIX is required" >&2; exit 1; }; \
	args=(--inventory "$${INVENTORY:?INVENTORY is required}" --config "$${COST_CONFIG:?COST_CONFIG is required}" --output "$${COST_REPORT_OUTPUT:-generated/$${PREFIX}-cost-report-v1}"); \
	if [[ -n "$${PRICES:-}" ]]; then args+=(--prices "$$PRICES"); fi; \
	if [[ -n "$${BILLING:-}" ]]; then args+=(--billing "$$BILLING"); fi; \
	if [[ -n "$${MACHINE_TYPES:-}" ]]; then args+=(--machine-types "$$MACHINE_TYPES"); fi; \
	if [[ -n "$${MACHINE_PRICES:-}" ]]; then args+=(--machine-prices "$$MACHINE_PRICES"); fi; \
	python3 scripts/cost_report.py "$${args[@]}"

test: init dashboard-test
	terraform test
	terraform init -backend=false -test-directory=tests/guarded-bastion
	python3 tests/test_guarded_bastion.py
	python3 tests/test_bastion_lifecycle.py
	python3 tests/test_generated_key_migration.py
	python3 tests/test_bastion_operations.py
	python3 tests/test_certificate_readiness.py
	bash tests/cloud_dns_sync.sh
	python3 tests/test_ingress_remediation.py
	python3 tests/test_yaml_plan.py
	python3 tests/test_cost_report.py
	terraform test -test-directory=tests/sample-profile -var-file=terraform.tfvars.sample
	terraform init -backend=false -test-directory=tests/bastion-bootstrap
	terraform test -test-directory=tests/bastion-bootstrap
	python3 tests/bastion-bootstrap/test_download.py
	python3 tests/ssh-override/test_key_override.py

safety:
	./scripts/check-sensitive-artifacts.sh

plan:
	@if [ -n "$${YAML_CONFIG:-}" ]; then python3 scripts/yaml_plan.py plan; elif [ -n "$${PLAN_FILE:-}" ]; then echo "PLAN_FILE for make plan requires YAML_CONFIG" >&2; exit 1; else terraform plan; fi

apply:
	@if [ -n "$${YAML_CONFIG:-}" ]; then echo "YAML_CONFIG is supported for plan only; apply the saved plan" >&2; exit 1; elif [ -n "$${PLAN_FILE:-}" ]; then python3 scripts/yaml_plan.py apply; else terraform apply; fi

docs:
	terraform-docs .

clean:
	rm -f tfplan
