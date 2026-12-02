#!/bin/sh
# Print the ALT p11 repository base URL this build should fetch from.
#
# ftp.altlinux.org is the origin (single host in Moscow) and regularly throttles
# CI runners to ~30 KB/s, which turns the 65 MB telegram-desktop RPM into a
# 35-minute download - the reason a dispatched build sat in "Bootstrap rootfs"
# for 20+ minutes without producing any output.
#
# The mirrors tracked by https://mirmon.altlinux.org/p11.html are 30-40x faster
# in practice (download.basealt.ru ~1.0 MB/s, mirror.yandex.ru ~1.1 MB/s from a
# residential link in CN). Probe them once per build with a ranged request for
# the RPMS.classic listing and keep the fastest responder.
#
# Override with ALT_MIRROR=<base url> (no trailing /p11). The chosen mirror is
# cached in .cache-rpms/.alt-mirror so the several scripts that need it during a
# single build probe only once; set ALT_MIRROR_REFRESH=1 to re-probe.
set -u

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
CACHE=${ALT_MIRROR_CACHE:-$REPO_ROOT/.cache-rpms/.alt-mirror}
PROBE_PATH=p11/branch/aarch64/RPMS.classic/
FALLBACK=http://ftp.altlinux.org/pub/distributions/ALTLinux

if [ -n "${ALT_MIRROR:-}" ]; then
	printf '%s\n' "$ALT_MIRROR"
	exit 0
fi
if [ -s "$CACHE" ] && [ "${ALT_MIRROR_REFRESH:-0}" != 1 ]; then
	cat "$CACHE"
	exit 0
fi

# Newline separated on purpose: probing is done one candidate at a time.
CANDIDATES=${ALT_MIRROR_CANDIDATES:-"http://download.basealt.ru/pub/distributions/ALTLinux
https://download.basealt.ru/pub/distributions/ALTLinux
http://mirror.yandex.ru/altlinux
http://mirror.mephi.ru/ALTLinux
http://ftp.altlinux.org/pub/distributions/ALTLinux"}

best=""
best_speed=0
old_ifs=$IFS
IFS='
'
for base in $CANDIDATES; do
	[ -n "$base" ] || continue
	speed=$(curl -s -o /dev/null --http1.1 --max-time 12 -r 0-399999 \
		--speed-time 8 --speed-limit 2048 \
		-w '%{speed_download}' "$base/$PROBE_PATH" 2>/dev/null || true)
	speed=${speed%%.*}
	case "$speed" in ''|*[!0-9]*) speed=0 ;; esac
	[ "${ALT_MIRROR_VERBOSE:-0}" = 1 ] && \
		printf 'alt-mirror: %8s B/s  %s\n' "$speed" "$base" >&2
	if [ "$speed" -gt "$best_speed" ]; then
		best_speed=$speed
		best=$base
	fi
done
IFS=$old_ifs

# Never fail the build over mirror selection: if nothing answered (offline
# cache-only run) fall back to the origin, which at least keeps the error
# messages familiar.
[ -n "$best" ] || best=$FALLBACK

if [ "${ALT_MIRROR_VERBOSE:-0}" = 1 ]; then
	printf 'alt-mirror: chose %s (%s B/s)\n' "$best" "$best_speed" >&2
fi

mkdir -p "${CACHE%/*}" 2>/dev/null || :
printf '%s\n' "$best" > "$CACHE" 2>/dev/null || :
printf '%s\n' "$best"
