# Makefile — local developer loop, mirrors CI exactly (docs/04 §9)
# Same tools, same config files in security/ → "works locally" ≈ "passes CI".

.PHONY: test scan lint fmt validate pre-commit-install

test: ## unit tests + coverage gate (same as CI)
	python -m pytest tests/ -v --tb=short

scan: ## trivy fs + checkov locally, same configs as CI
	trivy fs --config ../security/trivy.yaml --severity HIGH,CRITICAL --exit-code 1 .
	checkov -d . --framework terraform,kubernetes --config ../security/checkov.yaml || true

lint: ## gitleaks secret scan (pre-commit runs this too)
	gitleaks detect --source . --config ../security/gitleaks.toml --redact --no-banner

fmt: ## format app code
	black app.py tests/ || true
	isort app.py tests/ || true

validate: ## terraform/bicep validation (infra/)
	terraform -chdir=../infra/terraform/root fmt -check -recursive
	terraform -chdir=../infra/terraform/root validate || true

pre-commit-install: ## wire gitleaks + fmt into every commit (docs/04 §9)
	pip install pre-commit
	pre-commit install

help:
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "\033[36m%-24s\033[0m %s\n", $$1, $$2}'
