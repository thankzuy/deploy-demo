# Shortcuts. Everything runs in Docker, so you don't need Python installed.
IMAGE ?= deploy-demo
TAG ?= local
PYTHON_IMAGE := python:3.13-slim

.PHONY: help test up down logs smoke

help: ## Show this list
	@grep -E '^[a-z]+:.*## ' $(MAKEFILE_LIST) | awk -F ':.*## ' '{printf "  make %-6s %s\n", $$1, $$2}'

test: ## Run the linter and unit tests in a throwaway Python container
	docker run --rm -v "$(CURDIR):/src:ro" -v deploy-demo-pip-cache:/root/.cache/pip \
	  -e PYTHONDONTWRITEBYTECODE=1 -w /src $(PYTHON_IMAGE) \
	  sh -c "pip install --quiet --root-user-action=ignore -r requirements-dev.txt \
	    && ruff check --no-cache . && pytest -p no:cacheprovider"

.env:
	cp .env.example .env

up: .env ## Build and start the app at http://localhost:8000
	docker compose up --build --detach --wait
	@echo "App running at http://localhost:8000"

down: ## Stop the app (the database volume is kept)
	docker compose down

logs: ## Follow the logs
	docker compose logs --follow

smoke: ## Build the production image and run the same smoke test as CI
	docker build --build-arg APP_VERSION=$(TAG) --tag $(IMAGE):$(TAG) .
	APP_IMAGE=$(IMAGE) APP_TAG=$(TAG) scripts/smoke-test.sh
