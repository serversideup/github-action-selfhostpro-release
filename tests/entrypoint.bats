#!/usr/bin/env bats
#
# Offline unit tests for entrypoint.sh. Everything runs in dry_run mode, so no
# Self-Host Pro instance (and no curl/jq) is required.

setup() {
  ENTRY="$BATS_TEST_DIRNAME/../entrypoint.sh"
  TMPDIR_T="$(mktemp -d)"
  printf 'dummy binary' > "$TMPDIR_T/app.dmg"
  printf 'SIGNATURE_BLOB_123' > "$TMPDIR_T/app.dmg.sig"
}

teardown() {
  rm -rf "$TMPDIR_T"
}

# Run the entrypoint with a clean environment plus the given INPUT_* vars.
# Usage: run_entry INPUT_FOO=bar INPUT_BAZ=qux
run_entry() {
  run env -i PATH="$PATH" "$@" bash "$ENTRY"
}

@test "upload dry-run derives version from tag and strips leading v" {
  run_entry INPUT_COMMAND=upload INPUT_TEAM=acme INPUT_PRODUCT=polycast \
    INPUT_EMAIL=jay@example.com INPUT_TOKEN=tok \
    INPUT_FILE="$TMPDIR_T/app.dmg" INPUT_OS=macos INPUT_ARCH=arm64 \
    INPUT_DRY_RUN=true GITHUB_REF_NAME=v2.1.0
  [ "$status" -eq 0 ]
  [[ "$output" == *"/releases/2.1.0/artifacts"* ]]
}

@test "os and arch are case-folded" {
  run_entry INPUT_COMMAND=upload INPUT_TEAM=acme INPUT_PRODUCT=p \
    INPUT_EMAIL=e INPUT_TOKEN=t \
    INPUT_FILE="$TMPDIR_T/app.dmg" INPUT_OS=macOS INPUT_ARCH=ARM64 \
    INPUT_VERSION=1.0.0 INPUT_DRY_RUN=true
  [ "$status" -eq 0 ]
  [[ "$output" == *"os=macos"* ]]
  [[ "$output" == *"arch=arm64"* ]]
}

@test "signature auto-discovered from <file>.sig" {
  run_entry INPUT_COMMAND=upload INPUT_TEAM=acme INPUT_PRODUCT=p \
    INPUT_EMAIL=e INPUT_TOKEN=t \
    INPUT_FILE="$TMPDIR_T/app.dmg" INPUT_OS=macos INPUT_ARCH=arm64 \
    INPUT_VERSION=1.0.0 INPUT_DRY_RUN=true
  [ "$status" -eq 0 ]
  [[ "$output" == *"signature=SIGNATURE_BLOB_123"* ]]
}

@test "explicit signature input overrides the .sig file" {
  run_entry INPUT_COMMAND=upload INPUT_TEAM=acme INPUT_PRODUCT=p \
    INPUT_EMAIL=e INPUT_TOKEN=t \
    INPUT_FILE="$TMPDIR_T/app.dmg" INPUT_OS=macos INPUT_ARCH=arm64 \
    INPUT_SIGNATURE=EXPLICIT_SIG INPUT_VERSION=1.0.0 INPUT_DRY_RUN=true
  [ "$status" -eq 0 ]
  [[ "$output" == *"signature=EXPLICIT_SIG"* ]]
}

@test "upload never sends publish or channel" {
  run_entry INPUT_COMMAND=upload INPUT_TEAM=acme INPUT_PRODUCT=p \
    INPUT_EMAIL=e INPUT_TOKEN=t \
    INPUT_FILE="$TMPDIR_T/app.dmg" INPUT_OS=linux INPUT_ARCH=x64 \
    INPUT_PUBLISH=true INPUT_CHANNEL=stable INPUT_VERSION=1.0.0 INPUT_DRY_RUN=true
  [ "$status" -eq 0 ]
  [[ "$output" != *"publish="* ]]
  [[ "$output" != *"channel="* ]]
}

@test "finalize sends publish, channel, and notes" {
  run_entry INPUT_COMMAND=finalize INPUT_TEAM=acme INPUT_PRODUCT=p \
    INPUT_EMAIL=e INPUT_TOKEN=t \
    INPUT_VERSION=1.0.0 INPUT_PUBLISH=true INPUT_CHANNEL=stable INPUT_NOTES="hi" \
    INPUT_DRY_RUN=true
  [ "$status" -eq 0 ]
  [[ "$output" == *"/releases/1.0.0/finalize"* ]]
  [[ "$output" == *"publish=true"* ]]
  [[ "$output" == *"channel=stable"* ]]
  [[ "$output" == *"notes=hi"* ]]
}

@test "base_url trailing slash is normalized" {
  run_entry INPUT_COMMAND=finalize INPUT_TEAM=acme INPUT_PRODUCT=p \
    INPUT_EMAIL=e INPUT_TOKEN=t INPUT_BASE_URL="https://shp.example.test/" \
    INPUT_VERSION=1.0.0 INPUT_DRY_RUN=true
  [ "$status" -eq 0 ]
  [[ "$output" == *"https://shp.example.test/api/v1/ci/acme/p/releases/1.0.0/finalize"* ]]
}

@test "universal arch on non-macos warns but proceeds" {
  run_entry INPUT_COMMAND=upload INPUT_TEAM=acme INPUT_PRODUCT=p \
    INPUT_EMAIL=e INPUT_TOKEN=t \
    INPUT_FILE="$TMPDIR_T/app.dmg" INPUT_OS=linux INPUT_ARCH=universal \
    INPUT_VERSION=1.0.0 INPUT_DRY_RUN=true
  [ "$status" -eq 0 ]
  [[ "$output" == *"::warning::"* ]]
  [[ "$output" == *"/artifacts"* ]]
}

@test "missing team fails" {
  run_entry INPUT_COMMAND=upload INPUT_PRODUCT=p INPUT_EMAIL=e INPUT_TOKEN=t \
    INPUT_VERSION=1.0.0 INPUT_DRY_RUN=true
  [ "$status" -eq 1 ]
  [[ "$output" == *"'team' is required"* ]]
}

@test "missing os fails for upload" {
  run_entry INPUT_COMMAND=upload INPUT_TEAM=acme INPUT_PRODUCT=p \
    INPUT_EMAIL=e INPUT_TOKEN=t \
    INPUT_FILE="$TMPDIR_T/app.dmg" INPUT_ARCH=x64 INPUT_VERSION=1.0.0 INPUT_DRY_RUN=true
  [ "$status" -eq 1 ]
  [[ "$output" == *"'os' is required"* ]]
}

@test "invalid arch fails with a friendly message" {
  run_entry INPUT_COMMAND=upload INPUT_TEAM=acme INPUT_PRODUCT=p \
    INPUT_EMAIL=e INPUT_TOKEN=t \
    INPUT_FILE="$TMPDIR_T/app.dmg" INPUT_OS=linux INPUT_ARCH=amd64 \
    INPUT_VERSION=1.0.0 INPUT_DRY_RUN=true
  [ "$status" -eq 1 ]
  [[ "$output" == *"Invalid 'arch'"* ]]
}

@test "file not found fails" {
  run_entry INPUT_COMMAND=upload INPUT_TEAM=acme INPUT_PRODUCT=p \
    INPUT_EMAIL=e INPUT_TOKEN=t \
    INPUT_FILE="$TMPDIR_T/nope.dmg" INPUT_OS=linux INPUT_ARCH=x64 \
    INPUT_VERSION=1.0.0 INPUT_DRY_RUN=true
  [ "$status" -eq 1 ]
  [[ "$output" == *"File not found"* ]]
}

@test "unknown command fails" {
  run_entry INPUT_COMMAND=bogus INPUT_TEAM=acme INPUT_PRODUCT=p \
    INPUT_EMAIL=e INPUT_TOKEN=t INPUT_VERSION=1.0.0
  [ "$status" -eq 1 ]
  [[ "$output" == *"Unknown command"* ]]
}

@test "no version and no tag fails" {
  run_entry INPUT_COMMAND=finalize INPUT_TEAM=acme INPUT_PRODUCT=p \
    INPUT_EMAIL=e INPUT_TOKEN=t INPUT_DRY_RUN=true
  [ "$status" -eq 1 ]
  [[ "$output" == *"No 'version' provided"* ]]
}

@test "token is masked" {
  run_entry INPUT_COMMAND=finalize INPUT_TEAM=acme INPUT_PRODUCT=p \
    INPUT_EMAIL=e INPUT_TOKEN=super-secret INPUT_VERSION=1.0.0 INPUT_DRY_RUN=true
  [ "$status" -eq 0 ]
  [[ "$output" == *"::add-mask::super-secret"* ]]
}

# --- github-release mode -----------------------------------------------------

# Write a fixture release event to $EVENT. $1 = prerelease (true|false).
make_event() {
  EVENT="$TMPDIR_T/event.json"
  cat > "$EVENT" <<JSON
{ "release": { "tag_name": "v3.2.0", "body": "Notes for 3.2.0", "prerelease": $1,
  "assets": [
    {"name":"MyApp_3.2.0_aarch64.dmg","url":"u","browser_download_url":"b"},
    {"name":"MyApp_3.2.0_x64.dmg","url":"u","browser_download_url":"b"},
    {"name":"MyApp_3.2.0_x64.dmg.sig","url":"u","browser_download_url":"b"},
    {"name":"MyApp_3.2.0_x64-setup.exe","url":"u","browser_download_url":"b"},
    {"name":"MyApp_3.2.0_amd64.AppImage","url":"u","browser_download_url":"b"},
    {"name":"MyApp_3.2.0_universal.dmg","url":"u","browser_download_url":"b"},
    {"name":"checksums.txt","url":"u","browser_download_url":"b"}
  ] } }
JSON
}

@test "github-release classifies assets and maps Latest to stable" {
  make_event false
  run_entry GITHUB_EVENT_PATH="$EVENT" INPUT_COMMAND=github-release \
    INPUT_TEAM=acme INPUT_PRODUCT=polycast INPUT_EMAIL=e INPUT_TOKEN=t INPUT_DRY_RUN=true
  [ "$status" -eq 0 ]
  [[ "$output" == *"MyApp_3.2.0_aarch64.dmg → os=macos arch=arm64"* ]]
  [[ "$output" == *"MyApp_3.2.0_x64-setup.exe → os=windows arch=x64"* ]]
  [[ "$output" == *"MyApp_3.2.0_amd64.AppImage → os=linux arch=x64"* ]]
  [[ "$output" == *"MyApp_3.2.0_universal.dmg → os=macos arch=universal"* ]]
  [[ "$output" == *"finalize → publish=true channel=stable"* ]]
}

@test "github-release folds a .sig sidecar into its artifact" {
  make_event false
  run_entry GITHUB_EVENT_PATH="$EVENT" INPUT_COMMAND=github-release \
    INPUT_TEAM=acme INPUT_PRODUCT=p INPUT_EMAIL=e INPUT_TOKEN=t INPUT_DRY_RUN=true
  [ "$status" -eq 0 ]
  [[ "$output" == *"MyApp_3.2.0_x64.dmg → os=macos arch=x64 [+signature]"* ]]
  [[ "$output" == *"skip MyApp_3.2.0_x64.dmg.sig (signature sidecar)"* ]]
}

@test "github-release skips checksum/non-installer assets" {
  make_event false
  run_entry GITHUB_EVENT_PATH="$EVENT" INPUT_COMMAND=github-release \
    INPUT_TEAM=acme INPUT_PRODUCT=p INPUT_EMAIL=e INPUT_TOKEN=t INPUT_DRY_RUN=true
  [ "$status" -eq 0 ]
  [[ "$output" == *"skip checksums.txt (not an installer)"* ]]
}

@test "github-release maps a Pre-release to beta" {
  make_event true
  run_entry GITHUB_EVENT_PATH="$EVENT" INPUT_COMMAND=github-release \
    INPUT_TEAM=acme INPUT_PRODUCT=p INPUT_EMAIL=e INPUT_TOKEN=t INPUT_DRY_RUN=true
  [ "$status" -eq 0 ]
  [[ "$output" == *"pre-release"* ]]
  [[ "$output" == *"finalize → publish=true channel=beta"* ]]
}

@test "github-release clamps invalid os/arch pairs like the dashboard" {
  EVENT="$TMPDIR_T/clamp.json"
  cat > "$EVENT" <<'JSON'
{ "release": { "tag_name": "1.0.0", "body": "", "prerelease": false,
  "assets": [
    {"name":"App-x86.dmg","url":"u","browser_download_url":"b"},
    {"name":"App-universal.exe","url":"u","browser_download_url":"b"}
  ] } }
JSON
  run_entry GITHUB_EVENT_PATH="$EVENT" INPUT_COMMAND=github-release \
    INPUT_TEAM=a INPUT_PRODUCT=p INPUT_EMAIL=e INPUT_TOKEN=t INPUT_DRY_RUN=true
  [ "$status" -eq 0 ]
  # x86 is invalid for macOS -> clamps to arm64; universal invalid for windows -> clamps to x64
  [[ "$output" == *"App-x86.dmg → os=macos arch=arm64"* ]]
  [[ "$output" == *"App-universal.exe → os=windows arch=x64"* ]]
}

@test "github-release asset_map overrides inference and can skip" {
  EVENT="$TMPDIR_T/map.json"
  cat > "$EVENT" <<'JSON'
{ "release": { "tag_name": "1.0.0", "body": "", "prerelease": false,
  "assets": [
    {"name":"App-portable.bin","url":"u","browser_download_url":"b"},
    {"name":"App.AppImage","url":"u","browser_download_url":"b"}
  ] } }
JSON
  run_entry GITHUB_EVENT_PATH="$EVENT" INPUT_COMMAND=github-release \
    INPUT_TEAM=a INPUT_PRODUCT=p INPUT_EMAIL=e INPUT_TOKEN=t INPUT_DRY_RUN=true \
    INPUT_ASSET_MAP=$'App-portable.bin=linux/x64\nApp.AppImage=skip'
  [ "$status" -eq 0 ]
  [[ "$output" == *"App-portable.bin → os=linux arch=x64"* ]]
  [[ "$output" == *"skip App.AppImage (asset_map)"* ]]
}

@test "github-release classifies a macOS .app.tar.gz updater bundle (with its .sig)" {
  EVENT="$TMPDIR_T/tarball.json"
  cat > "$EVENT" <<'JSON'
{ "release": { "tag_name": "v0.6.0", "body": "", "prerelease": false,
  "assets": [
    {"name":"Polycast_0.6.0_aarch64.app.tar.gz","url":"u","browser_download_url":"b"},
    {"name":"Polycast_0.6.0_aarch64.app.tar.gz.sig","url":"u","browser_download_url":"b"}
  ] } }
JSON
  run_entry GITHUB_EVENT_PATH="$EVENT" INPUT_COMMAND=github-release \
    INPUT_TEAM=a INPUT_PRODUCT=p INPUT_EMAIL=e INPUT_TOKEN=t INPUT_DRY_RUN=true
  [ "$status" -eq 0 ]
  # Classified as macOS without the "could not infer OS" fallback warning,
  # and its sidecar signature folded in.
  [[ "$output" == *"Polycast_0.6.0_aarch64.app.tar.gz → os=macos arch=arm64 [+signature]"* ]]
  [[ "$output" == *"skip Polycast_0.6.0_aarch64.app.tar.gz.sig (signature sidecar)"* ]]
  [[ "$output" != *"Could not infer OS"* ]]
}

@test "github-release without a release event fails" {
  run_entry INPUT_COMMAND=github-release INPUT_TEAM=a INPUT_PRODUCT=p \
    INPUT_EMAIL=e INPUT_TOKEN=t INPUT_DRY_RUN=true
  [ "$status" -eq 1 ]
  [[ "$output" == *"must run on a 'release' event"* ]]
}
