SHELL := /usr/bin/env bash

.PHONY: init fmt fmt-check validate test test-cost cost-inventory cost-report cost-example safety plan docs clean

PYTHON ?= python3
COST_INPUT_DIR ?= cost-inputs
COST_INVENTORY ?= $(COST_INPUT_DIR)/inventory.json
COST_CONFIG ?= $(COST_INPUT_DIR)/config.json
COST_CATALOG ?=
COST_BILLING ?=
COST_OUTPUT_PREFIX ?= generated/cost-report
TF_COST_JSON ?= $(COST_INPUT_DIR)/terraform-show.json
TF_COST_CAPTURED_AT ?=
TF_COST_SOURCE ?=

init:
	terraform init -backend=false

fmt:
	terraform fmt -recursive

fmt-check:
	terraform fmt -check -recursive

validate: init fmt-check
	terraform validate

test: init
	terraform test

test-cost:
	$(PYTHON) -m unittest discover -s tests -p 'test_cost_*.py' -v

cost-inventory:
	$(PYTHON) scripts/cost_report.py inventory --terraform-json "$(TF_COST_JSON)" \
		--retrieved-at "$(TF_COST_CAPTURED_AT)" --source "$(TF_COST_SOURCE)" --output "$(COST_INVENTORY)"

cost-report:
	$(PYTHON) scripts/cost_report.py report --inventory "$(COST_INVENTORY)" --config "$(COST_CONFIG)" \
		$(if $(COST_CATALOG),--catalog "$(COST_CATALOG)") $(if $(COST_BILLING),--billing "$(COST_BILLING)") \
		--output-prefix "$(COST_OUTPUT_PREFIX)"

cost-example:
	$(MAKE) cost-report COST_INVENTORY=examples/cost/inventory.json COST_CONFIG=examples/cost/config.json \
		COST_CATALOG=examples/cost/catalog.json COST_BILLING=examples/cost/billing.json \
		COST_OUTPUT_PREFIX=generated/example-cost-report

safety:
	./scripts/check-sensitive-artifacts.sh

plan:
	terraform plan

docs:
	terraform-docs .

clean:
	rm -f tfplan
