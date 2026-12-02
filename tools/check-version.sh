#!/bin/sh
# Determine the latest telegram-desktop version available in ALT Linux p11.
#
# Primary source: pkgs.org's ALT Linux page for telegram-desktop.
# Because pkgs.org serves a human-verification challenge (HTTP 402) to some
# IPs, fall back to the official ALT p11 aarch64 repository directory listing.
#
# Prints the version NVR (e.g. 7.4.4-alt1) on stdout and writes it to
# $GITHUB_OUTPUT (key: version) when running in Actions. Sets changed=true /
# false by comparing against LATEST_VERSION.
set -eu

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$REPO_ROOT"
UA='Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36'
MIRROR=${ALT_MIRROR:-$("$REPO_ROOT/tools/alt-mirror.sh")}

extract_nvr() {
	# Accepts HTML or plain text; extracts a version from an RPM filename like
	# telegram-desktop-7.4.4-alt1.aarch64.rpm.
	grep -oE 'telegram-desktop-[0-9][^"<[:space:]]*\.aarch64\.rpm' \
		| sed 's/^telegram-desktop-//; s/\.aarch64\.rpm$//' \
		| grep -E '^[0-9].*-alt[0-9]+$' \
		| sort -V -u | tail -n 1 || true
}

VERSION=""
PKGURL="https://pkgs.org/download/telegram-desktop"

echo "check-version: trying pkgs.org ($PKGURL)" >&2
body=$(curl -fsSL --http1.1 --max-time 30 -A "$UA" "$PKGURL" 2>/dev/null || true)
if [ -n "$body" ] && ! printf '%s' "$body" | grep -qi "verify you're human"; then
	# pkgs.org links to per-package pages like
	# .../telegram-desktop-7.4.4-alt1-aarch64-rpm.html
	VERSION=$(printf '%s' "$body" \
		| grep -oE 'telegram-desktop-[0-9][0-9A-Za-z._+-]*-alt[0-9]+-aarch64-rpm\.html' \
		| sed -E 's/^telegram-desktop-//; s/-aarch64-rpm\.html$//' \
		| sort -V -u | tail -n 1 || true)
fi

if [ -z "$VERSION" ]; then
	echo "check-version: pkgs.org unavailable; falling back to ALT mirror" >&2
	# ALT's front end negotiates broken HTTP/2 (PROTOCOL_ERROR) and the directory
	# listing is ~1.3 MB, which regularly takes longer than half a minute from
	# GitHub's runners, so give it room and try both schemes before giving up.
	for url in "$MIRROR/p11/branch/aarch64/RPMS.classic/" \
		   "$(printf '%s' "$MIRROR" | sed 's|^https:|http:|')/p11/branch/aarch64/RPMS.classic/"; do
		body=$(curl -fsSL --http1.1 --compressed --retry 2 --retry-delay 2 \
			--max-time 300 --speed-time 60 --speed-limit 4096 \
			-A "$UA" "$url" 2>/dev/null || true)
		VERSION=$(printf '%s' "$body" | extract_nvr || true)
		[ -n "$VERSION" ] && break
	done
fi

if [ -z "$VERSION" ]; then
	# Never fail the whole pipeline on a flaky lookup: a workflow_dispatch run
	# should still build, and a scheduled run should simply skip this time.
	echo "check-version: WARNING could not determine the ALT telegram version;" >&2
	echo "check-version: WARNING building $(cat LATEST_VERSION) as requested" >&2
	VERSION=$(cat LATEST_VERSION)
	CHANGED=false
else
	CURRENT=$(cat LATEST_VERSION)
	echo "check-version: ALT=$VERSION local=$CURRENT" >&2
	CHANGED=false
	[ "$VERSION" = "$CURRENT" ] || CHANGED=true
fi

echo "$VERSION"
if [ -n "${GITHUB_OUTPUT:-}" ]; then
	printf 'version=%s\nchanged=%s\n' "$VERSION" "$CHANGED" >> "$GITHUB_OUTPUT"
fi
