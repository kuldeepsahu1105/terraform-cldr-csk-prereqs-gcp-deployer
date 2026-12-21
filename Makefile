SHELL := /usr/bin/env bash

.PHONY: init fmt fmt-check validate dashboard-test test safety plan apply docs clean

export PREFIX WORKSPACE YAML_CONFIG PLAN_FILE TF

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

test: init dashboard-test
	terraform test
	terraform init -backend=false -test-directory=tests/guarded-bastion
	python3 tests/test_guarded_bastion.py
	python3 tests/test_bastion_lifecycle.py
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
