SHELL := /usr/bin/env bash

.PHONY: init fmt fmt-check validate dashboard-test test safety plan docs clean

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
	python3 tests/test_bastion_lifecycle.py
	terraform test -test-directory=tests/sample-profile -var-file=terraform.tfvars.sample
	terraform init -backend=false -test-directory=tests/bastion-bootstrap
	terraform test -test-directory=tests/bastion-bootstrap
	python3 tests/bastion-bootstrap/test_download.py
	python3 tests/ssh-override/test_key_override.py

safety:
	./scripts/check-sensitive-artifacts.sh

plan:
	terraform plan

docs:
	terraform-docs .

clean:
	rm -f tfplan
