#!/usr/bin/env bash
set -euo pipefail

# ---------------------------------------------------------------------------
# Self-Host Pro — Publish Release (composite action entrypoint)
#
# Commands:
#   upload          POST {base}/api/v1/ci/{team}/{product}/releases/{version}/artifacts
#   finalize        POST {base}/api/v1/ci/{team}/{product}/releases/{version}/finalize
#   github-release  Mirror an `on: release` event to Self-Host Pro: classify each
#                   attached asset, upload them all, then finalize to a channel.
#
# Auth: HTTP Basic — username = account email, password = team access token
#       (the same credentials used for `docker login`).
# ---------------------------------------------------------------------------

SELF="$0"

fail() { echo "::error::$1"; exit 1; }
warn() { echo "::warning::$1"; }

# Lowercase a value (bash 3.2 compatible — no ${var,,}).
lc() { printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]'; }

# Trim leading/trailing whitespace.
trim() {
  local s="${1:-}"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

# Append "key=value" to $GITHUB_OUTPUT when running inside GitHub Actions.
emit_output() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf '%s=%s\n' "$1" "$2" >> "$GITHUB_OUTPUT"
  fi
}

# Append a line to the job step summary when present.
emit_summary() {
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    printf '%s\n' "$1" >> "$GITHUB_STEP_SUMMARY"
  fi
}

# ===========================================================================
# Filename → os/arch classification.
#
# This mirrors the Self-Host Pro dashboard's ArtifactPicker.vue detectPlatform()
# exactly, so an asset classified here lands the same as one uploaded via the UI.
# Keep these rules in sync with that component.
# ===========================================================================

default_arch_for_os() {
  case "$1" in
    macos)   printf 'arm64' ;;
    windows) printf 'x64' ;;
    linux)   printf 'x64' ;;
  esac
}

# Is $2 (arch) valid for $1 (os)? macOS allows universal; only macOS allows it.
valid_arch_for_os() {
  case "$1" in
    macos)   case "$2" in arm64|x64|universal) return 0 ;; esac ;;
    windows) case "$2" in x64|arm64|x86) return 0 ;; esac ;;
    linux)   case "$2" in x64|arm64|x86) return 0 ;; esac ;;
  esac
  return 1
}

# Detect arch from a lowercased filename (first match wins). Empty if no match.
detect_arch() {
  local lower="$1" re
  re='aarch64|arm64|apple[-_ ]?silicon|[-_]arm([-_.]|$)'
  [[ "$lower" =~ $re ]] && { printf 'arm64'; return 0; }
  [[ "$lower" =~ universal ]] && { printf 'universal'; return 0; }
  re='x86[-_]?64|x64|amd64|intel'
  [[ "$lower" =~ $re ]] && { printf 'x64'; return 0; }
  re='i386|ia32|win32|x86|[-_]386([-_.]|$)'
  [[ "$lower" =~ $re ]] && { printf 'x86'; return 0; }
  return 0
}

# Classify $1 (filename) -> sets CL_OS, CL_ARCH, CL_DEFAULTED (1 if os was guessed).
classify() {
  local name="$1" lower ext os arch
  lower="$(lc "$name")"
  # macOS's Tauri update bundle is a compound `.app.tar.gz`; `${lower##*.}`
  # would see only `gz`, so match the full extension first.
  case "$lower" in
    *.app.tar.gz) ext="app.tar.gz" ;;
    *)            ext="${lower##*.}"; [ "$ext" = "$lower" ] && ext="" ;;
  esac
  CL_DEFAULTED=0
  case "$ext" in
    app.tar.gz|dmg|pkg)  os="macos" ;;
    exe|msi)             os="windows" ;;
    deb|rpm|appimage)    os="linux" ;;
    *)                   os="macos"; CL_DEFAULTED=1 ;;
  esac
  arch="$(detect_arch "$lower")"
  [ -n "$arch" ] || arch="$(default_arch_for_os "$os")"
  valid_arch_for_os "$os" "$arch" || arch="$(default_arch_for_os "$os")"
  CL_OS="$os"
  CL_ARCH="$arch"
}

# ===========================================================================
# github-release helpers
# ===========================================================================

# Look up a filename in INPUT_ASSET_MAP. Echoes the mapped value
# ("os/arch", "os/arch/format", or "skip") or nothing.
asset_map_lookup() {
  local target="$1" line key val
  [ -n "${INPUT_ASSET_MAP:-}" ] || return 0
  while IFS= read -r line; do
    line="${line%$'\r'}"
    case "$(trim "$line")" in ''|'#'*) continue ;; esac
    key="$(trim "${line%%=*}")"
    val="$(trim "${line#*=}")"
    if [ "$key" = "$target" ]; then
      printf '%s' "$val"
      return 0
    fi
  done < <(printf '%s\n' "${INPUT_ASSET_MAP}")
  return 0
}

# Download a release asset to $4. Prefers the authenticated API URL ($2),
# falls back to the public browser_download_url ($3).
download_asset() {
  local name="$1" aurl="$2" burl="$3" dest="$4"
  local tok="${INPUT_GITHUB_TOKEN:-${GITHUB_TOKEN:-}}"
  if [ -n "$tok" ] && [ -n "$aurl" ]; then
    curl -fsSL -H "Authorization: Bearer ${tok}" -H "Accept: application/octet-stream" \
      "$aurl" -o "$dest" || fail "Failed to download asset '${name}'."
  elif [ -n "$burl" ]; then
    curl -fsSL "$burl" -o "$dest" || fail "Failed to download asset '${name}'."
  else
    fail "No download URL for asset '${name}'."
  fi
}

# Find a signature sidecar (<name>.sig / <name>.asc) for an artifact.
# In dry mode prints "present" if one exists; otherwise downloads it and prints
# its contents (to be passed as the artifact's signature).
find_signature() {
  local base="$1" event="$2" tmp="$3" dry="$4" sext signame sigurl sigburl sigdest
  for sext in sig asc; do
    signame="${base}.${sext}"
    if printf '%s\n' "$ALL_NAMES" | grep -Fxq "$signame"; then
      if [ "$dry" = "true" ]; then printf 'present'; return 0; fi
      sigurl="$(jq -r --arg n "$signame" '.release.assets[] | select(.name==$n) | .url // empty' "$event")"
      sigburl="$(jq -r --arg n "$signame" '.release.assets[] | select(.name==$n) | .browser_download_url // empty' "$event")"
      sigdest="${tmp}/${signame}"
      download_asset "$signame" "$sigurl" "$sigburl" "$sigdest"
      cat "$sigdest"
      return 0
    fi
  done
  return 0
}

do_github_release() {
  local event="${GITHUB_EVENT_PATH:-}"
  { [ -n "$event" ] && [ -f "$event" ]; } || fail "command=github-release must run on a 'release' event (no GITHUB_EVENT_PATH found)."
  command -v jq >/dev/null 2>&1 || fail "jq is required for command=github-release."
  jq -e '.release' "$event" >/dev/null 2>&1 || fail "No '.release' in the event payload — trigger this job with 'on: release'."

  local tag version body prerelease channel
  tag="$(jq -r '.release.tag_name // empty' "$event")"
  [ -n "$tag" ] || fail "Release has no tag_name."
  version="${tag#v}"; version="${version#V}"
  body="$(jq -r '.release.body // ""' "$event")"
  prerelease="$(jq -r '.release.prerelease // false' "$event")"

  if [ "$prerelease" = "true" ]; then
    channel="${INPUT_PRERELEASE_CHANNEL:-beta}"
    echo "Release ${tag} is a pre-release → version ${version}, channel '${channel:-<none>}'."
  else
    channel="${INPUT_LATEST_CHANNEL:-stable}"
    echo "Release ${tag} is latest → version ${version}, channel '${channel:-<none>}'."
  fi

  ALL_NAMES="$(jq -r '.release.assets[]?.name' "$event")"

  local dry; dry="$(lc "${INPUT_DRY_RUN:-false}")"
  local tmp=""
  if [ "$dry" != "true" ]; then
    command -v curl >/dev/null 2>&1 || fail "curl is required for command=github-release."
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
  fi

  local count=0
  local asset name aurl burl lower ext mapped os arch dest sigval note
  while IFS= read -r asset; do
    [ -n "$asset" ] || continue
    name="$(printf '%s' "$asset" | jq -r '.name')"
    aurl="$(printf '%s' "$asset" | jq -r '.url // empty')"
    burl="$(printf '%s' "$asset" | jq -r '.browser_download_url // empty')"
    lower="$(lc "$name")"
    ext="${lower##*.}"; [ "$ext" = "$lower" ] && ext=""

    mapped="$(asset_map_lookup "$name")"
    if [ "$mapped" = "skip" ]; then
      echo "skip ${name} (asset_map)"
      continue
    fi

    # Signature sidecars are folded into their artifact, never uploaded alone.
    case "$ext" in
      sig|asc) echo "skip ${name} (signature sidecar)"; continue ;;
    esac

    # Other non-installer sidecars (only auto-skipped when not explicitly mapped).
    if [ -z "$mapped" ]; then
      case "$ext" in
        sha256|sha512|sha1|md5|txt|json|yml|yaml|sbom)
          echo "skip ${name} (not an installer)"; continue ;;
      esac
    fi

    if [ -n "$mapped" ]; then
      os="${mapped%%/*}"
      arch="${mapped#*/}"; arch="${arch%%/*}"
      case "$os" in macos|windows|linux) ;; *) fail "asset_map for '${name}': invalid os '${os}'." ;; esac
      case "$arch" in arm64|x64|x86|universal) ;; *) fail "asset_map for '${name}': invalid arch '${arch}'." ;; esac
    else
      classify "$name"
      os="$CL_OS"; arch="$CL_ARCH"
      if [ "$CL_DEFAULTED" = "1" ]; then
        warn "Could not infer OS for '${name}' (unrecognized extension) — defaulted to ${os}/${arch}. Add an 'asset_map' entry to override."
      fi
    fi

    sigval="$(find_signature "$name" "$event" "$tmp" "$dry")"
    count=$((count + 1))

    if [ "$dry" = "true" ]; then
      note=""; [ -n "$sigval" ] && note=" [+signature]"
      echo "upload ${name} → os=${os} arch=${arch}${note}"
      continue
    fi

    dest="${tmp}/${name}"
    download_asset "$name" "$aurl" "$burl" "$dest"
    INPUT_COMMAND=upload \
      INPUT_BASE_URL="${INPUT_BASE_URL:-}" INPUT_TEAM="$INPUT_TEAM" INPUT_PRODUCT="$INPUT_PRODUCT" \
      INPUT_EMAIL="$INPUT_EMAIL" INPUT_TOKEN="$INPUT_TOKEN" \
      INPUT_VERSION="$version" INPUT_FILE="$dest" INPUT_OS="$os" INPUT_ARCH="$arch" \
      INPUT_SIGNATURE="$sigval" INPUT_MAX_RETRIES="${INPUT_MAX_RETRIES:-3}" \
      INPUT_DRY_RUN=false \
      bash "$SELF" </dev/null
  done < <(jq -c '.release.assets[]?' "$event")

  [ "$count" -gt 0 ] || fail "No uploadable assets found in release ${tag}."

  if [ "$dry" = "true" ]; then
    echo "finalize → publish=true channel=${channel:-<none>}"
    emit_output "version" "$version"
    return 0
  fi

  echo "Finalizing release ${version}..."
  INPUT_COMMAND=finalize \
    INPUT_BASE_URL="${INPUT_BASE_URL:-}" INPUT_TEAM="$INPUT_TEAM" INPUT_PRODUCT="$INPUT_PRODUCT" \
    INPUT_EMAIL="$INPUT_EMAIL" INPUT_TOKEN="$INPUT_TOKEN" \
    INPUT_VERSION="$version" INPUT_PUBLISH=true INPUT_CHANNEL="$channel" INPUT_NOTES="$body" \
    INPUT_MAX_RETRIES="${INPUT_MAX_RETRIES:-3}" INPUT_DRY_RUN=false \
    bash "$SELF" </dev/null
}

# ===========================================================================
# Entry
# ===========================================================================

# --- Never leak tokens into logs ---
if [ -n "${INPUT_TOKEN:-}" ]; then
  echo "::add-mask::${INPUT_TOKEN}"
fi
if [ -n "${INPUT_GITHUB_TOKEN:-}" ]; then
  echo "::add-mask::${INPUT_GITHUB_TOKEN}"
fi

# --- Required credentials / target ---
[ -n "${INPUT_TEAM:-}" ]    || fail "'team' is required (the team URL slug)."
[ -n "${INPUT_PRODUCT:-}" ] || fail "'product' is required (the product URL slug)."
[ -n "${INPUT_EMAIL:-}" ]   || fail "'email' is required (HTTP Basic username)."
[ -n "${INPUT_TOKEN:-}" ]   || fail "'token' is required (team access token)."

COMMAND="$(lc "${INPUT_COMMAND:-upload}")"

# github-release orchestrates upload + finalize over a release event's assets.
if [ "$COMMAND" = "github-release" ]; then
  do_github_release
  exit 0
fi

# --- Resolve version: explicit input, else the pushed git tag (leading v/V stripped) ---
VERSION="${INPUT_VERSION:-}"
if [ -z "$VERSION" ]; then
  VERSION="${GITHUB_REF_NAME:-}"
fi
VERSION="${VERSION#v}"
VERSION="${VERSION#V}"
[ -n "$VERSION" ] || fail "No 'version' provided and no git tag to derive it from."

BASE="${INPUT_BASE_URL:-https://app.selfhostpro.com}"
BASE="${BASE%/}"
RELEASE_URL="${BASE}/api/v1/ci/${INPUT_TEAM}/${INPUT_PRODUCT}/releases/${VERSION}"

# --- Build the curl form args + endpoint per command ---
ARGS=()
SUMMARY_OSARCH="–"

case "$COMMAND" in
  upload)
    ENDPOINT="${RELEASE_URL}/artifacts"

    [ -n "${INPUT_FILE:-}" ] || fail "'file' is required for command=upload."
    [ -f "${INPUT_FILE}" ]   || fail "File not found: ${INPUT_FILE}"

    OS="$(lc "${INPUT_OS:-}")"
    case "$OS" in
      macos|windows|linux) ;;
      "") fail "'os' is required for command=upload (macos | windows | linux)." ;;
      *)  fail "Invalid 'os' value '${INPUT_OS}'. Expected one of: macos | windows | linux." ;;
    esac

    ARCH="$(lc "${INPUT_ARCH:-}")"
    case "$ARCH" in
      arm64|x64|x86|universal) ;;
      "") fail "'arch' is required for command=upload (arm64 | x64 | x86 | universal)." ;;
      *)  fail "Invalid 'arch' value '${INPUT_ARCH}'. Expected one of: arm64 | x64 | x86 | universal." ;;
    esac

    if [ "$ARCH" = "universal" ] && [ "$OS" != "macos" ]; then
      warn "arch 'universal' is conventionally macOS-only; uploading it for os '${OS}'."
    fi

    # Signature: explicit input, else <file>.sig on disk, else none.
    SIG="${INPUT_SIGNATURE:-}"
    if [ -z "$SIG" ] && [ -f "${INPUT_FILE}.sig" ]; then
      SIG="$(cat "${INPUT_FILE}.sig")"
      echo "Found signature file: ${INPUT_FILE}.sig"
    fi

    ARGS+=( -F "file=@${INPUT_FILE}" -F "os=${OS}" -F "arch=${ARCH}" )
    [ -n "${INPUT_FORMAT:-}" ] && ARGS+=( -F "format=${INPUT_FORMAT}" )
    [ -n "$SIG" ]              && ARGS+=( -F "signature=${SIG}" )
    [ -n "${INPUT_NOTES:-}" ]  && ARGS+=( -F "notes=${INPUT_NOTES}" )

    # NOTE: publish/channel are intentionally NOT sent on upload, so a parallel
    # matrix can never publish a release mid-build. Use command=finalize for that.
    SUMMARY_OSARCH="${OS}/${ARCH}"
    ;;

  finalize)
    ENDPOINT="${RELEASE_URL}/finalize"
    ARGS+=( -F "publish=${INPUT_PUBLISH:-true}" )
    [ -n "${INPUT_CHANNEL:-}" ] && ARGS+=( -F "channel=${INPUT_CHANNEL}" )
    [ -n "${INPUT_NOTES:-}" ]   && ARGS+=( -F "notes=${INPUT_NOTES}" )
    ;;

  *)
    fail "Unknown command '${INPUT_COMMAND:-}' (expected 'upload', 'finalize', or 'github-release')."
    ;;
esac

# --- Dry run: print the composed request and stop (no jq/curl needed) ---
if [ "$(lc "${INPUT_DRY_RUN:-false}")" = "true" ]; then
  echo "DRY RUN → POST ${ENDPOINT}"
  printf '  %s\n' "${ARGS[@]}"
  emit_output "version" "$VERSION"
  exit 0
fi

command -v curl >/dev/null 2>&1 || fail "curl is required (available on GitHub-hosted runners)."
command -v jq   >/dev/null 2>&1 || fail "jq is required (available on GitHub-hosted runners)."

BODY_FILE="$(mktemp)"
trap 'rm -f "$BODY_FILE"' EXIT

# --- Send with retries on 429 / 5xx / transport errors; fail fast on other 4xx ---
MAX_RETRIES="${INPUT_MAX_RETRIES:-3}"
attempt=1
http_code="000"
while : ; do
  curl_rc=0
  # Accept: application/json so Self-Host Pro returns JSON errors (422/401/…)
  # instead of redirecting to an HTML page on a validation/auth failure.
  http_code="$(curl -sS \
    -u "${INPUT_EMAIL}:${INPUT_TOKEN}" \
    -H "Accept: application/json" \
    -o "$BODY_FILE" \
    -w '%{http_code}' \
    "${ARGS[@]}" \
    "$ENDPOINT")" || curl_rc=$?

  # A non-zero curl exit means a transport-level failure (DNS, TLS, reset, ...).
  if [ "$curl_rc" -ne 0 ]; then
    http_code="000"
  fi

  case "$http_code" in
    2*)
      break
      ;;
    000|429|5*)
      if [ "$attempt" -ge "$MAX_RETRIES" ]; then
        break
      fi
      echo "Attempt ${attempt}/${MAX_RETRIES} failed (HTTP ${http_code}); retrying in $(( attempt * 3 ))s..."
      sleep "$(( attempt * 3 ))"
      attempt="$(( attempt + 1 ))"
      ;;
    *)
      break
      ;;
  esac
done

# --- Surface failures using the API's JSON message + validation errors ---
if [ "${http_code:0:1}" != "2" ]; then
  msg="$(jq -r '.message // empty' "$BODY_FILE" 2>/dev/null || true)"
  errs="$(jq -r 'if .errors then ([.errors | to_entries[] | "\(.key): \(.value | join("; "))"] | join(" | ")) else empty end' "$BODY_FILE" 2>/dev/null || true)"
  detail="$msg"
  if [ -n "$errs" ]; then
    detail="${detail:+$detail — }$errs"
  fi
  if [ -z "$detail" ]; then
    detail="$(cat "$BODY_FILE" 2>/dev/null || true)"
  fi
  fail "Self-Host Pro returned HTTP ${http_code}. ${detail:-(no response body)}"
fi

# --- Outputs ---
release_status="$(jq -r '.release.status // empty' "$BODY_FILE" 2>/dev/null || true)"
artifact_id="$(jq -r '.artifact.id // empty' "$BODY_FILE" 2>/dev/null || true)"
size_bytes="$(jq -r '.artifact.size_bytes // empty' "$BODY_FILE" 2>/dev/null || true)"
checksum="$(jq -r '.artifact.checksum // empty' "$BODY_FILE" 2>/dev/null || true)"

emit_output "version" "$VERSION"
emit_output "release_status" "$release_status"
emit_output "artifact_id" "$artifact_id"

echo "✓ ${COMMAND} succeeded for ${INPUT_PRODUCT} ${VERSION} (status: ${release_status:-ok})."

# --- Step summary ---
checksum_disp="–"
if [ -n "$checksum" ]; then
  checksum_disp="${checksum:0:12}…"
fi
emit_summary "### Self-Host Pro release"
emit_summary ""
emit_summary "| Version | Command | OS/Arch | Status | Size (bytes) | Checksum |"
emit_summary "|---|---|---|---|---|---|"
emit_summary "| ${VERSION} | ${COMMAND} | ${SUMMARY_OSARCH} | ${release_status:-ok} | ${size_bytes:-–} | ${checksum_disp} |"
