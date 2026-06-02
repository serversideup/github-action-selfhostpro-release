# Changelog

All notable changes to this action are documented here. This project adheres to
[Semantic Versioning](https://semver.org/) and the format of
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added
- Initial release of the `serversideup/github-action-selfhostpro-release` composite action.
- `upload` command — upload one artifact (`file` + `os` + `arch`) to a version's draft release.
- `finalize` command — publish a release and optionally promote it to a channel.
- `github-release` command — mirror an `on: release` event to Self-Host Pro in one step: infer
  `os`/`arch` from each asset's filename (matching the dashboard), attach `.sig`/`.asc` signatures,
  upload every binary, then finalize. Maps Latest → `stable` and Pre-release → `beta` (overridable
  via `latest_channel` / `prerelease_channel`), with an `asset_map` escape hatch and a
  `github_token` input for downloading assets.
- Version derived from the pushed git tag when `version` is omitted (leading `v`/`V` stripped).
- Automatic `<file>.sig` signature discovery; `signature` input to override.
- Client-side `os`/`arch` validation and case-folding (fail fast before a server `422`).
- Retries on `429` / `5xx` / transport errors with linear backoff; fail-fast on other `4xx`.
- Token masking, `dry_run` mode, action outputs (`version`, `release_status`, `artifact_id`), and a
  job Step Summary table.

[Unreleased]: https://github.com/serversideup/github-action-selfhostpro-release/commits/main
