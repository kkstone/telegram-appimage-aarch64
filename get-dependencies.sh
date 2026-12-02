#!/bin/sh
# Bootstrap the ALT Linux p11 aarch64 build environment from the frozen,
# verified snapshot of the WebKit2GTK-4.0 closure.
#
# Why a snapshot: ALT has removed libwebkit2gtk4.0 from all current repos
# (only 4.1 / 6.0 remain). The snapshot preserves the exact library closure
# that produces the WebKit2GTK-4.0 AppImage. Only the Telegram binary itself
# is refreshed from the official ALT mirror on each build, so new Telegram
# releases are still picked up automatically.
#
# The snapshot is not stored in this repository: at ~467 MiB it would consume
# the whole Git LFS quota of the account. It is fetched by object id from the
# public LFS store of the repository that maintains it.
#
# Environment:
#   SNAPSHOT_SOURCE=owner/repo  repository hosting the snapshot (the workflow
#                               passes the SNAPSHOT_SOURCE repository variable)
#   SNAP_URL=<direct url>       fetch the tarball over plain HTTPS instead
set -eu

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
export REPO_ROOT
cd "$REPO_ROOT"

ARCH=$(uname -m)
[ "$ARCH" = aarch64 ] || { echo "ERROR: must run on aarch64, got $ARCH" >&2; exit 1; }

# Pick the fastest ALT p11 mirror (download.basealt.ru / mirror.yandex.ru are
# 30-40x faster than the Moscow origin, which throttles CI to ~30 KB/s).
MIRROR=${ALT_MIRROR:-$("$REPO_ROOT/tools/alt-mirror.sh")}
echo "  mirror: $MIRROR"
ROOTFS="$REPO_ROOT/alt-rootfs"
CACHE="$REPO_ROOT/.cache-rpms"
SNAP="$REPO_ROOT/assets/alt-p11-wk40-rootfs.zst"

# Snapshot identity (Git LFS object of the hosting repository).
SNAP_REPO=${SNAP_REPO:-${SNAPSHOT_SOURCE:-}}
SNAP_OID=${SNAP_OID:-cccbd4999ed2584b5d37dfbd2855e0d77f1d8eb705234919cabc10013e0ba002}
SNAP_SIZE=${SNAP_SIZE:-489113228}

[ -n "$SNAP_REPO" ] || [ -n "${SNAP_URL:-}" ] || {
	echo "ERROR: no snapshot source configured." >&2
	echo "       Set SNAPSHOT_SOURCE=owner/repo (repository variable in CI) or" >&2
	echo "       SNAP_URL=<direct url> pointing at the frozen rootfs tarball." >&2
	exit 1
}

snapshot_present() {
	[ -f "$SNAP" ] || return 1
	# A Git LFS pointer file is ~134 bytes; only a real payload counts.
	[ "$(wc -c < "$SNAP")" -gt 1000000 ]
}

fetch_snapshot() {
	mkdir -p "$(dirname "$SNAP")"
	if [ -n "${SNAP_URL:-}" ]; then
		echo "  downloading snapshot from \$SNAP_URL"
		curl -fL --http1.1 --retry 3 --retry-delay 5 --max-time 1800 -C - \
			-o "$SNAP" "$SNAP_URL"
		return
	fi
	echo "  resolving snapshot $SNAP_OID from $SNAP_REPO (Git LFS)"
	body=$(curl -fsSL --http1.1 --retry 3 --retry-delay 5 --max-time 120 \
		-X POST \
		-H "Accept: application/vnd.git-lfs+json" \
		-H "Content-Type: application/vnd.git-lfs+json" \
		-d "{\"operation\":\"download\",\"transfers\":[\"basic\"],\"objects\":[{\"oid\":\"$SNAP_OID\",\"size\":$SNAP_SIZE}]}" \
		"https://github.com/$SNAP_REPO.git/info/lfs/objects/batch") || {
		echo "ERROR: cannot reach the LFS batch endpoint of $SNAP_REPO" >&2
		exit 1
	}
	href=$(printf '%s' "$body" | python3 -c '
import json, sys
obj = json.load(sys.stdin)["objects"][0]
if "error" in obj:
    sys.exit("LFS error: %s" % obj["error"])
print(obj["actions"]["download"]["href"])
') || {
		echo "ERROR: snapshot $SNAP_OID is not available in $SNAP_REPO" >&2
		echo "       Set SNAP_URL=<direct url> to provide it another way." >&2
		exit 1
	}
	rm -f "$SNAP"
	curl -fL --http1.1 --retry 3 --retry-delay 5 --max-time 1800 -C - \
		-o "$SNAP" "$href"
}

echo "Fetching frozen ALT p11 rootfs snapshot..."
echo "---------------------------------------------------------------"
command -v zstd >/dev/null || { echo "ERROR: zstd not available" >&2; exit 1; }
snapshot_present || fetch_snapshot
snapshot_present || { echo "ERROR: snapshot missing: $SNAP" >&2; exit 1; }
zstd -t "$SNAP" >/dev/null 2>&1 || { echo "ERROR: $SNAP is corrupt" >&2; exit 1; }

# Only unpack when the rootfs is not already populated.
if [ ! -x "$ROOTFS/usr/bin/apt-cache" ] || [ ! -f "$ROOTFS/usr/lib64/libwebkit2gtk-4.0.so.37" ]; then
	rm -rf "$ROOTFS"
	mkdir -p "$ROOTFS"
	zstd -dc "$SNAP" | tar -xf - -C "$ROOTFS" --no-same-owner
fi
echo "  rootfs ready ($(du -sh "$ROOTFS" | cut -f1))"

# The snapshot was frozen from the dependency closure of telegram-desktop +
# libwebkit2gtk-4.0, which only pulls gst-plugins-base/bad. WebKit needs the
# whole media stack (core elements, the plugin scanner, demuxers and decoders
# from good/ugly/libav) or no voice/video note ever plays. Install it into the
# unpacked rootfs when absent, and verify it either way.
echo "Ensuring the GStreamer media stack ..."
echo "---------------------------------------------------------------"
./tools/install-gst-stack.sh

# Refresh the Telegram binary to the version we are building. The workflow
# writes the target version into LATEST_VERSION before invoking this script.
mkdir -p "$CACHE"
VERSION=$(cat LATEST_VERSION)
echo "Ensuring Telegram binary == $VERSION ..."
echo "---------------------------------------------------------------"
# Discover the exact RPM filename from the mirror listing (handles any
# upstream version string without hardcoding it).
# Abort (and retry) instead of hanging forever when a mirror stalls mid-transfer.
CURL_OPTS="--http1.1 --retry 3 --retry-delay 2 --max-time 900 --speed-time 60 --speed-limit 4096"
# Prefer the exact filename for the pinned version: the yandex listing alone is
# ~14 MB, and a 404 is cheaper than downloading it.
RPMFN="telegram-desktop-${VERSION}.aarch64.rpm"
if ! curl -fsIL $CURL_OPTS -o /dev/null "$MIRROR/p11/branch/aarch64/RPMS.classic/$RPMFN"; then
	RPMFN=$(curl -fsSL $CURL_OPTS "$MIRROR/p11/branch/aarch64/RPMS.classic/" \
		| grep -oE "telegram-desktop-${VERSION}[^\"<]*aarch64\.rpm" | sort -u | tail -n 1)
fi
[ -n "$RPMFN" ] || { echo "ERROR: no RPM found for telegram-desktop-$VERSION" >&2; exit 1; }
RPM="$CACHE/$RPMFN"
if [ ! -s "$RPM" ]; then
	curl -fsSL $CURL_OPTS -o "$RPM" "$MIRROR/p11/branch/aarch64/RPMS.classic/$RPMFN"
fi
# Extract the Telegram binary over the rootfs. alt.sh maps the repo at /work
# and drops us at the rootfs root, so reference the RPM by its /work path and
# unpack into / (cutdown to just the Telegram payload).
if [ -x "$ROOTFS/usr/bin/Telegram" ] && cmp -s "$RPM" "$CACHE/.installed-$(basename "$RPM")" 2>/dev/null; then
	echo "  Telegram binary already current"
else
	./tools/alt.sh sh -c 'cd / && rpm2cpio "/work/.cache-rpms/$1" | cpio -idmu --no-absolute-filenames 2>/dev/null' sh "$RPMFN"
	cp "$RPM" "$CACHE/.installed-$(basename "$RPM")"
fi
echo "  installed $RPMFN"

echo "Seeding offline build helpers..."
echo "---------------------------------------------------------------"
mkdir -p "$ROOTFS/usr/local/bin"
cp tools/quick-sharun.sh "$ROOTFS/usr/local/bin/quick-sharun"
chmod +x "$ROOTFS/usr/local/bin/quick-sharun"
cp appimagetool "$ROOTFS/usr/local/bin/appimagetool" 2>/dev/null || :
chmod +x "$ROOTFS/usr/local/bin/appimagetool" 2>/dev/null || :

mkdir -p "$ROOTFS/var/lib/dbus" "$ROOTFS/etc"
HEX=$(cat /proc/sys/kernel/random/uuid | tr -d '-')
echo "$HEX" > "$ROOTFS/etc/machine-id"
cp "$ROOTFS/etc/machine-id" "$ROOTFS/var/lib/dbus/machine-id"

echo "Bootstrap complete. Run /bin/sh ./make-appimage.sh next."
