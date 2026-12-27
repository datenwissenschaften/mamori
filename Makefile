# The checks CI runs, and a push that scans the outgoing commits for secrets first.
# The script tests need bash, awk and python3: run them on Linux or in WSL.
GITLEAKS ?= gitleaks
GITLEAKS_VERSION := 8.30.1
GIT ?= git
PRETTIER := npx --yes prettier@3.8.1
SKILLS_REF := uvx --python 3.13 --from 'git+https://github.com/agentskills/agentskills.git@83021e2be457a9b6679148719c1f6074f0ad975e\#subdirectory=skills-ref' skills-ref
AGENT := cd agent && uv run --locked
PYTHON_TREES := . ../skills/mamori/agent ../skills/mamori/scripts/stack/compose.py
FORMATTED := '**/*.md' '.github/**/*.yml' '.github/plugin/*.json' '.agents/plugins/*.json' '.claude-plugin/*.json' '.codex-plugin/*.json' package.json 'tests/*.mjs' 'contracts/**/*.json'
VERSION ?= $(shell node -p 'require("./package.json").version')

.PHONY: check lint test e2e format scanner secrets scan-secrets push dist

check: lint test secrets

lint:
	$(PRETTIER) --check $(FORMATTED)
	$(SKILLS_REF) validate skills/mamori
	find skills/mamori/scripts tests/e2e -name '*.sh' -exec shellcheck --severity=warning {} +
	$(AGENT) ruff check $(PYTHON_TREES)
	$(AGENT) ruff format --check $(PYTHON_TREES)
	$(AGENT) mypy

test:
	node --test tests/*.test.mjs
	$(AGENT) pytest -q

# Needs root, systemd, Docker and a disposable machine (CI): LUKS with a local Tang server, real compose stacks.
e2e:
	sudo bash tests/e2e/volume.sh
	sudo bash tests/e2e/stack.sh

format:
	$(PRETTIER) --write $(FORMATTED)
	$(AGENT) ruff format $(PYTHON_TREES)

# A missing scanner or another version fails like a finding.
scanner:
	@$(GITLEAKS) version 2>/dev/null | grep -qx '$(GITLEAKS_VERSION)' || { echo "gitleaks $(GITLEAKS_VERSION) is required, set GITLEAKS=<path>" >&2; exit 1; }

secrets: scanner
	$(GITLEAKS) dir --redact .

scan-secrets: scanner
	$(GITLEAKS) git --redact --log-opts="HEAD --not --remotes" .

push: scan-secrets
	$(GIT) push $(PUSH_ARGS)

# The skill as a reproducible tarball with its SHA-256, named by VERSION (CI passes a prerelease version).
dist:
	mkdir -p dist
	epoch="$$($(GIT) show -s --format=%ct HEAD)" && tar --sort=name --owner=0 --group=0 --numeric-owner \
		--mtime="@$$epoch" -czf dist/mamori-$(VERSION).tar.gz skills/mamori LICENSE
	cd dist && sha256sum mamori-$(VERSION).tar.gz >mamori-$(VERSION).tar.gz.sha256
