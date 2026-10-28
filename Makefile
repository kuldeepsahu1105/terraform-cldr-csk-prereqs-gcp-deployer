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
	python3 scripts/validate-grafana-dashboards.py

test: init dashboard-test
	terraform test

safety:
	./scripts/check-sensitive-artifacts.sh

plan:
	terraform plan

docs:
	terraform-docs .

clean:
	rm -f tfplan
