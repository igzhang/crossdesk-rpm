#!/usr/bin/env python3
"""Resolve the newest upstream CrossDesk release that ships a Linux .deb.

Prints a JSON document with the upstream tag, derived RPM version/release and
the selected official .deb asset. With --env FILE it also appends
GitHub-Actions-style ``key=value`` lines (for $GITHUB_OUTPUT).

Only Python's standard library is used so it runs on any runner/container.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

UPSTREAM_REPO = os.environ.get("UPSTREAM_REPO", "kunkundi/crossdesk")
API = "https://api.github.com"

_DEB_RE = re.compile(r"^crossdesk-linux-(?P<arch>amd64|arm64)-.+\.deb$")
_CORE_VERSION_RE = re.compile(r"^(\d+(?:\.\d+){1,3})(.*)$")


def parse_rpm_identity(tag: str) -> tuple[str, str]:
    """Map an upstream tag to RPM Version/Release with monotonic ordering.

    RPM does not allow '-' in Version, so the dotted numeric prefix becomes
    Version and the remaining suffix becomes Release. Upstream uses two
    suffixes for the same core version:
      v1.7.13-20261217    -> Version 1.7.13, Release 20261217
      v1.7.13-4-20261221  -> Version 1.7.13, Release 20261221.4
      v1.7.11-20261214    -> Version 1.7.11, Release 20261214
      v1.7.12             -> Version 1.7.12, Release 1

    A leading date keeps ordering chronological regardless of whether the
    upstream tag has a sequence number ("-4-") or not; putting the sequence
    number after the date makes 20261221.4 newer than 20261217.
    """
    body = tag[1:] if tag.startswith("v") else tag
    match = _CORE_VERSION_RE.match(body)
    if not match:
        raise SystemExit(f"Cannot derive RPM version from upstream tag {tag!r}")
    version, suffix = match.group(1), match.group(2).strip("-")
    if not suffix:
        return version, "1"

    tokens = [token for token in re.split(r"[-_.]+", suffix) if token]
    date = next((token for token in tokens if re.fullmatch(r"\d{8}", token)), "")
    others = [
        re.sub(r"[^0-9A-Za-z.]+", ".", token).strip(".")
        for token in tokens
        if token != date
    ]
    others = [token for token in others if token]

    if date:
        release = date + ("." + ".".join(others) if others else "")
    else:
        release = ".".join(others) if others else "1"
        if not re.match(r"^[0-9]", release):
            release = "0." + release
    return version, release


def _api_get(url: str, token: str):
    request = urllib.request.Request(
        url,
        headers={
            "Accept": "application/vnd.github+json",
            "User-Agent": "crossdesk-rpm-ci",
            "X-GitHub-Api-Version": "2022-11-28",
        },
    )
    if token:
        request.add_header("Authorization", f"Bearer {token}")
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.load(response)
    except urllib.error.HTTPError as exc:
        raise SystemExit(f"GitHub API {url} failed: HTTP {exc.code} {exc.reason}") from exc
    except Exception as exc:  # network / TLS / malformed JSON
        raise SystemExit(f"GitHub API {url} failed: {exc}") from exc


def pick_release(explicit_tag: str, token: str, arch: str = "amd64"):
    if explicit_tag:
        release = _api_get(
            f"{API}/repos/{UPSTREAM_REPO}/releases/tags/{urllib.parse.quote(explicit_tag, safe='')}",
            token,
        )
        candidates = [release]
    else:
        candidates = _api_get(f"{API}/repos/{UPSTREAM_REPO}/releases?per_page=40", token)
        # Do not rely on API ordering alone: sort newest published first.
        candidates = sorted(
            (item for item in candidates if isinstance(item, dict)),
            key=lambda item: item.get("published_at") or item.get("created_at") or "",
            reverse=True,
        )

    asset_re = re.compile(rf"^crossdesk-linux-{re.escape(arch)}-.*\.deb$")
    for release in candidates:
        if not isinstance(release, dict) or release.get("draft"):
            continue
        for asset in release.get("assets", []):
            if asset_re.match(asset.get("name", "")):
                return release, asset
    raise SystemExit(
        f"No published {UPSTREAM_REPO} release with crossdesk-linux-{arch}-*.deb was found"
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--tag",
        default="",
        help="Upstream release tag (e.g. v1.7.11-2-20261215); empty selects the newest release with a Linux .deb",
    )
    parser.add_argument("--arch", default="amd64", choices=["amd64"])
    parser.add_argument(
        "--env",
        default="",
        help="Also append key=value lines to this file (e.g. $GITHUB_OUTPUT)",
    )
    args = parser.parse_args()

    token = os.environ.get("GITHUB_TOKEN", "") or os.environ.get("GH_TOKEN", "")
    release, asset = pick_release(args.tag.strip(), token, args.arch)
    tag = release["tag_name"]
    version, rpm_release = parse_rpm_identity(tag)

    digest = (asset.get("digest") or "").strip()
    deb_sha256 = digest.split(":", 1)[1] if digest.lower().startswith("sha256:") else ""

    meta = {
        "upstream_repo": UPSTREAM_REPO,
        "tag": tag,
        "release_url": release.get("html_url", ""),
        "published_at": release.get("published_at", ""),
        "rpm_version": version,
        "rpm_release": rpm_release,
        "deb_name": asset["name"],
        "deb_url": asset["browser_download_url"],
        "deb_size": asset.get("size", 0),
        "deb_sha256": deb_sha256,
    }
    print(json.dumps(meta, indent=2, ensure_ascii=False))

    if args.env:
        with open(args.env, "a", encoding="utf-8") as handle:
            for key, value in meta.items():
                handle.write(f"{key}={value}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
