# Contributing

Issues and pull requests are welcome.

## Conventions

- Small pull requests, one change each.
- Tests first: describe a changed script's behavior as a failing test in [tests](tests), then make it pass and refactor.
- [Conventional Commits](https://www.conventionalcommits.org/): `!` or a `BREAKING CHANGE` footer for breaking changes, `feat:` for new guidance or scripts, `fix:` for corrections.
- Note user-facing changes under Unreleased in the [changelog](CHANGELOG.md).

## Changing the skill

Mamori must work on its own on any Debian-family machine: the scripts apply the baseline, and the skill keeps generic advice to one checklist line each. Integrate a new lesson into its existing reference and link every new reference or script from [SKILL.md](skills/mamori/SKILL.md).

Scripts stay small and idempotent, start with `set -euo pipefail`, and take every required value as an argument without defaults. Never commit addresses, host names, server paths, emails, or account IDs. Use the documentation ranges `192.0.2.0/24`, `198.51.100.0/24`, `203.0.113.0/24` and `example.com` in tests and docs.

## Checks

Run what the [quality workflow](.github/workflows/quality.yml) runs before you open a pull request:

```bash
npx --yes prettier@3.8.1 --check '**/*.md' '.github/**/*.yml' '.github/plugin/*.json' '.agents/plugins/*.json' '.claude-plugin/*.json' '.codex-plugin/*.json' package.json 'tests/*.mjs'
uvx --python 3.13 --from 'git+https://github.com/agentskills/agentskills.git@83021e2be457a9b6679148719c1f6074f0ad975e#subdirectory=skills-ref' skills-ref validate skills/mamori
shellcheck --severity=warning skills/mamori/scripts/*.sh skills/mamori/scripts/nameserver/*.sh
node --test tests/*.test.mjs
gitleaks dir --redact .
```

The script tests need bash, awk, and python3, so run them on Linux or in WSL.

## Releases

Use [Semantic Versioning](https://semver.org/). Update the version in `package.json` and the Claude Code, Codex, and Copilot manifests together, update the [changelog](CHANGELOG.md), and push a matching `vX.Y.Z` tag after verification.
