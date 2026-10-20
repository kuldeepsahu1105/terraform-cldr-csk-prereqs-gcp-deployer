SHELL := /usr/bin/env bash

.PHONY: init fmt fmt-check validate test plan docs clean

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

plan:
	terraform plan

docs:
	terraform-docs .

clean:
	rm -f tfplan
