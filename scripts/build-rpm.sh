#!/usr/bin/env bash
# Build a Fedora RPM from the official CrossDesk Linux .deb.
#
# Requirements: rpmbuild, ar, tar, xz, curl, sha256sum, python3
# (on Fedora: sudo dnf install rpm-build binutils xz curl python3).
#
# Usage:
#   ./scripts/build-rpm.sh [--meta meta.json] [--tag <upstream-tag>] [--dist <dir>]
#
# Without --meta/--tag the script resolves the newest upstream release that
# ships a Linux .deb via scripts/resolve_upstream.py.
set -euo pipefail
export LC_ALL=C

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT/dist"
META_FILE=""
TAG=""

usage() {
  cat <<'EOF'
Usage: scripts/build-rpm.sh [options]

Options:
  --meta FILE     Build from a meta.json produced by scripts/resolve_upstream.py
  --tag TAG       Upstream release tag (e.g. v1.7.11-2-20261215); default: latest
  --dist DIR      Output directory for built RPMs (default: ./dist)
  -h, --help      Show this help

Environment:
  GITHUB_TOKEN / GH_TOKEN   Optional token used when querying the GitHub API
  MAINTAINER                RPM changelog maintainer (default: CrossDesk RPM Maintainer <...>)
  SOURCE_DATE_EPOCH         Optional timestamp for the RPM changelog date
EOF
}

die() {
  echo "error: $*" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --meta)
      [[ $# -ge 2 ]] || die "--meta requires a file argument"
      META_FILE="$2"
      shift 2
      ;;
    --tag)
      [[ $# -ge 2 ]] || die "--tag requires an argument"
      TAG="$2"
      shift 2
      ;;
    --dist)
      [[ $# -ge 2 ]] || die "--dist requires a directory argument"
      DIST_DIR="$2"
      shift 2
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

for tool in rpmbuild ar tar xz sha256sum python3; do
  command -v "$tool" >/dev/null 2>&1 || die "missing required tool: $tool"
done

WORK="$(mktemp -d "${TMPDIR:-/tmp}/crossdesk-rpm.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

if [[ -z "$META_FILE" ]]; then
  META_FILE="$WORK/meta.json"
  if [[ -n "$TAG" ]]; then
    python3 "$ROOT/scripts/resolve_upstream.py" --tag "$TAG" > "$META_FILE"
  else
    python3 "$ROOT/scripts/resolve_upstream.py" > "$META_FILE"
  fi
fi
[[ -f "$META_FILE" ]] || die "meta file not found: $META_FILE"

meta_get() {
  python3 - "$META_FILE" "$1" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    data = json.load(handle)
value = data.get(sys.argv[2], "")
print(value if value is not None else "")
PY
}

TAG="$(meta_get tag)"
RPM_VERSION="$(meta_get rpm_version)"
RPM_RELEASE="$(meta_get rpm_release)"
DEB_NAME="$(meta_get deb_name)"
DEB_URL="$(meta_get deb_url)"
EXPECTED_SHA256="$(meta_get deb_sha256)"

[[ -n "$TAG" ]] || die "meta is missing 'tag'"
[[ -n "$RPM_VERSION" ]] || die "meta is missing 'rpm_version'"
[[ -n "$RPM_RELEASE" ]] || die "meta is missing 'rpm_release'"
[[ -n "$DEB_NAME" ]] || die "meta is missing 'deb_name'"
[[ -n "$DEB_URL" ]] || die "meta is missing 'deb_url'"
[[ "$DEB_NAME" != */* && "$DEB_NAME" != *" "* ]] || die "unexpected deb_name: $DEB_NAME"

echo "Building RPM for CrossDesk ${TAG}: Version=${RPM_VERSION} Release=${RPM_RELEASE}"

# --- fetch and verify the official .deb -------------------------------------
DEB_CACHE="$ROOT/SOURCES/$DEB_NAME"
ensure_deb() {
  if [[ -f "$DEB_CACHE" ]]; then
    if [[ -z "$EXPECTED_SHA256" ]] ||
      [[ "$(sha256sum "$DEB_CACHE" | awk '{print $1}')" == "$EXPECTED_SHA256" ]]; then
      return 0
    fi
    echo "Cached $DEB_NAME does not match expected SHA-256; downloading again." >&2
  fi
  command -v curl >/dev/null 2>&1 || die "missing required tool: curl"
  mkdir -p "$(dirname "$DEB_CACHE")"
  local tmp="$DEB_CACHE.tmp.$$"
  curl -fsSL --retry 3 --connect-timeout 30 -o "$tmp" "$DEB_URL"
  mv "$tmp" "$DEB_CACHE"
}
ensure_deb
DEB="$DEB_CACHE"
DEB_SHA256="$(sha256sum "$DEB" | awk '{print $1}')"
if [[ -n "$EXPECTED_SHA256" && "$DEB_SHA256" != "$EXPECTED_SHA256" ]]; then
  die "SHA-256 mismatch for $DEB_NAME: expected $EXPECTED_SHA256, got $DEB_SHA256"
fi
echo "Upstream asset: $DEB_NAME (sha256 $DEB_SHA256)"

# --- generate the .spec from the template -----------------------------------
[[ -f "$ROOT/LICENSE" ]] || die "missing LICENSE file at $ROOT/LICENSE"
[[ -f "$ROOT/SPECS/crossdesk.spec.in" ]] || die "missing SPECS/crossdesk.spec.in"

MAINTAINER="${MAINTAINER:-CrossDesk RPM Maintainer <crossdesk-rpm@users.noreply.github.com>}"
if [[ -n "${SOURCE_DATE_EPOCH:-}" ]]; then
  CHANGELOG_DATE="$(date -u -d "@${SOURCE_DATE_EPOCH}" +'%a %b %d %Y')"
else
  CHANGELOG_DATE="$(date +'%a %b %d %Y')"
fi

TOP="$WORK/rpmbuild"
mkdir -p "$TOP"/{BUILD,BUILDROOT,RPMS,SOURCES,SPECS,SRPMS}
cp "$DEB" "$TOP/SOURCES/$DEB_NAME"
cp "$ROOT/LICENSE" "$TOP/SOURCES/LICENSE"
SPEC="$TOP/SPECS/crossdesk.spec"

SPEC_APP_VERSION="$RPM_VERSION" \
  SPEC_RPM_RELEASE="$RPM_RELEASE" \
  SPEC_DEB_TAG="$TAG" \
  SPEC_DEB_NAME="$DEB_NAME" \
  SPEC_DEB_URL="$DEB_URL" \
  SPEC_DEB_SHA256="$DEB_SHA256" \
  SPEC_CHANGELOG_DATE="$CHANGELOG_DATE" \
  SPEC_MAINTAINER="$MAINTAINER" \
  python3 - "$ROOT/SPECS/crossdesk.spec.in" "$SPEC" <<'PY'
import os
import re
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    spec = handle.read()

keys = (
    "APP_VERSION",
    "RPM_RELEASE",
    "DEB_TAG",
    "DEB_NAME",
    "DEB_URL",
    "DEB_SHA256",
    "CHANGELOG_DATE",
    "MAINTAINER",
)
for key in keys:
    spec = spec.replace(f"@{key}@", os.environ[f"SPEC_{key}"])

leftover = sorted(set(re.findall(r"@[A-Z][A-Z0-9_]*@", spec)))
if leftover:
    raise SystemExit(f"Unresolved spec placeholders: {', '.join(leftover)}")

with open(sys.argv[2], "w", encoding="utf-8") as handle:
    handle.write(spec)
PY

# --- build -------------------------------------------------------------------
echo "Running rpmbuild..."
if ! rpmbuild --define "_topdir $TOP" -ba "$SPEC" >"$WORK/rpmbuild.log" 2>&1; then
  echo "----- rpmbuild log (tail) -----" >&2
  tail -n 80 "$WORK/rpmbuild.log" >&2
  die "rpmbuild failed"
fi

RPM_FILE="$(find "$TOP/RPMS" -type f -name '*.rpm' ! -name '*.src.rpm' | head -n 1)"
SRPM_FILE="$(find "$TOP/SRPMS" -type f -name '*.src.rpm' | head -n 1)"
[[ -n "$RPM_FILE" ]] || die "rpmbuild produced no binary RPM"
[[ -n "$SRPM_FILE" ]] || die "rpmbuild produced no source RPM"

RPM_BASE="$(basename "$RPM_FILE")"
SRPM_BASE="$(basename "$SRPM_FILE")"

# Sanity-check the package contents before publishing it.
CONTENTS="$(rpm -qpl "$RPM_FILE")"
grep -qx '/usr/bin/crossdesk' <<<"$CONTENTS" || die "RPM is missing /usr/bin/crossdesk"
if grep -q 'package-name' <<<"$CONTENTS"; then
  die "package-name update marker must not be shipped in the RPM"
fi

# --- collect outputs -----------------------------------------------------------
mkdir -p "$DIST_DIR"
rm -f "$DIST_DIR"/crossdesk-*.rpm "$DIST_DIR"/crossdesk-*.src.rpm "$DIST_DIR"/SHA256SUMS "$DIST_DIR"/build-info.txt
cp "$RPM_FILE" "$DIST_DIR/$RPM_BASE"
cp "$SRPM_FILE" "$DIST_DIR/$SRPM_BASE"
(
  cd "$DIST_DIR"
  sha256sum "$RPM_BASE" "$SRPM_BASE" >SHA256SUMS.tmp
  mv SHA256SUMS.tmp SHA256SUMS
)
cat >"$DIST_DIR/build-info.txt" <<EOF
upstream_tag=$TAG
rpm_version=$RPM_VERSION
rpm_release=$RPM_RELEASE
deb_name=$DEB_NAME
deb_url=$DEB_URL
deb_sha256=$DEB_SHA256
rpm_file=$RPM_BASE
srpm_file=$SRPM_BASE
EOF

echo
echo "Built packages in $DIST_DIR:"
echo "  $RPM_BASE"
echo "  $SRPM_BASE"
echo "  SHA256SUMS"
