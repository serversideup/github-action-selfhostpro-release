# Contributing

Thanks for helping improve the Self-Host Pro release action! It's a small composite action, so the
contribution loop is fast.

## Project layout

| Path | What it is |
|---|---|
| `action.yml` | Action metadata, inputs/outputs, and the composite step that runs the entrypoint |
| `entrypoint.sh` | All logic (bash + `curl` + `jq`) |
| `tests/entrypoint.bats` | Offline unit tests ([bats](https://github.com/bats-core/bats-core)) — no live instance needed |
| `.github/workflows/lint.yml` | `shellcheck` + `actionlint` |
| `.github/workflows/test.yml` | Gated live smoke test against a staging instance |

## Local development

You need `bash`, `curl`, `jq`, and (for the checks) `shellcheck`, `actionlint`, and `bats`.

```bash
# Lint
shellcheck entrypoint.sh

# Run the offline test suite
bats tests/

# Try a command without sending anything (dry run prints the composed request)
INPUT_COMMAND=upload INPUT_TEAM=acme INPUT_PRODUCT=demo \
INPUT_EMAIL=you@example.com INPUT_TOKEN=xxx \
INPUT_FILE=./MyApp.dmg INPUT_OS=macos INPUT_ARCH=arm64 \
INPUT_DRY_RUN=true bash entrypoint.sh
```

The entrypoint is written to be POSIX-friendly and runs on bash 3.2+ (so it works on stock macOS as
well as GitHub-hosted runners). Please keep it `shellcheck`-clean and avoid bash 4+ only features
(`${var,,}`, `mapfile`, associative arrays, …).

## Pull requests

1. Keep changes focused and add/adjust a `bats` test for any behavior change.
2. Run `shellcheck entrypoint.sh` and `bats tests/` before opening the PR.
3. Update the `README.md` inputs/outputs tables and `CHANGELOG.md` when you change the interface.

## Reporting issues

Open an issue with the workflow snippet, the action version, and the (masked) log output. For
security reports, see [SECURITY.md](./SECURITY.md) instead.
