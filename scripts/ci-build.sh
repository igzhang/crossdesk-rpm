#!/usr/bin/env bash
# Entry point for the Fedora container used by CI (and local Docker builds).
# Installs the minimal RPM build toolchain if it is missing, then builds.
set -euo pipefail

if ! command -v rpmbuild >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
  if [[ "$(id -u)" -ne 0 ]]; then
    echo "error: run this inside the fedora:45 container (or install rpm-build, binutils, xz, curl, python3 on the host)" >&2
    exit 1
  fi
  dnf -q -y install --setopt=install_weak_deps=False rpm-build binutils xz curl python3 >/dev/null
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "$SCRIPT_DIR/build-rpm.sh" "$@"
