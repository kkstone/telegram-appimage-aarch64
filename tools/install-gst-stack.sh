#!/bin/sh
# Ensure the frozen ALT p11 rootfs carries a COMPLETE GStreamer 1.26 stack.
#
# Why this exists
# ---------------
# The frozen snapshot (assets/alt-p11-wk40-rootfs.zst) was produced from the
# dependency closure of `telegram-desktop` + `libwebkit2gtk-4.0` only.  WebKit
# pulls `gst-plugins-base` and `gst-plugins-bad`, but NOT:
#
#   * gstreamer1.0          -> libgstcoreelements.so (queue/capsfilter/filesrc)
#                              and the out-of-process gst-plugin-scanner
#   * gst-plugins-good1.0   -> isomp4 / matroska / audioparsers / wavparse /
#                              flac / vpx / id3demux / rtp / videomixer ...
#   * gst-plugins-ugly1.0   -> mpg123 / mpeg2dec / a52dec / x264 ...
#   * gst-libav             -> avdec_* / avdemux_* (ffmpeg bridge)
#
# The AppImage therefore launched fine but every WebProcess media load failed:
#
#   External plugin loader failed ... GST_PLUGIN_SCANNER
#   can't find typefind element, decodebin will not work
#   Your GStreamer installation is missing a plug-in
#
# i.e. no voice notes, no video messages, no mini-app audio/video.
#
# How
# ---
# ALT dropped libwebkit2gtk-4.0 from its repositories, so the WebKit half of the
# snapshot cannot be resolved any more and `apt-get install` is off-limits (it
# would need a full index refresh and could touch the frozen stack).  Instead
# the exact GStreamer RPMs of the same branch/version are downloaded and
# unpacked into the rootfs with rpm2cpio.  Their runtime dependencies are all
# already present - verified by an ldd sweep over every plugin at the end - so
# no dependency solving is needed.
#
# Idempotent: if every required plugin and the scanner are already there, it
# does nothing but verify.  Re-freeze with tools/freeze-rootfs.sh afterwards if
# you want the snapshot to carry the stack.
#
# Usage:
#   tools/install-gst-stack.sh              # install if missing, then verify
#   tools/install-gst-stack.sh --verify     # verify only (fast, CI gate)
set -eu

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$REPO_ROOT"

ROOTFS=${ALT_ROOTFS:-$REPO_ROOT/alt-rootfs}
GST_PLUGINS_DIR="$ROOTFS/usr/lib64/gstreamer-1.0"
GST_VERSION=${GST_VERSION:-1.26.10}
MIRROR=${ALT_MIRROR:-$("$REPO_ROOT/tools/alt-mirror.sh")}
CURL_OPTS="--http1.1 --retry 3 --retry-delay 2 --max-time 900 --speed-time 60 --speed-limit 4096"
CACHE="$REPO_ROOT/.cache-rpms"

[ -d "$ROOTFS/usr" ] || {
	echo "ERROR: $ROOTFS is not a populated ALT rootfs (run get-dependencies.sh first)" >&2
	exit 1
}

# Packages that make up the media stack.  `gstreamer1.0` is the core package
# and the one that was missing entirely; the other three only add elements.
# gst-plugins-bad1.0/base1.0 are already in the snapshot (pulled by WebKit).
GST_PACKAGES="gstreamer1.0 gst-plugins-base1.0 gst-plugins-good1.0 gst-plugins-ugly1.0 gst-libav"

# Plugins that must exist for WebKit media to work: "<plugin>|<what breaks>".
# One per line: entries contain spaces, so never word-split them (see read_lines).
CRITICAL_PLUGINS="libgstcoreelements.so|core elements (queue/filesrc/capsfilter) - decodebin cannot build a pipeline
libgsttypefindfunctions.so|typefind - the 'can't find typefind element' abort
libgstplayback.so|decodebin/playbin - no demux->decode autoplugging
libgstapp.so|appsrc/appsink - WebKit feeds media through these
libgstaudioconvert.so|audio format conversion
libgstaudioresample.so|audio resampling
libgstvolume.so|volume element behind the WebKit audio sink
libgstautodetect.so|autoaudiosink
libgstpulseaudio.so|pulsesink (desktop audio backend)
libgstvideoconvertscale.so|video conversion/scaling for video notes
libgstisomp4.so|MP4/M4A demuxer - Telegram voice/video notes
libgstmatroska.so|WebM/MKV demuxer
libgstaudioparsers.so|AAC/MP3/FLAC raw audio parsers
libgstlibav.so|ffmpeg bridge (avdec_*) - fallback decoder for H.264/AAC"

# Decoder coverage we report on.  Missing entries are warnings, not errors:
# it depends on what ALT p11 actually builds for aarch64.
REPORT_PLUGINS="
libgstogg.so libgstvorbis.so libgstopus.so libgstwavparse.so libgstflac.so
libgstid3demux.so libgsticydemux.so libgstmpegaudioparse.so libgstmpg123.so
libgstmpeg2dec.so libgsta52dec.so libgstx264.so libgstvpx.so libgstjpeg.so
libgstpng.so libgstvideoparsersbad.so libgstopenh264.so libgstfdkaac.so
libgstrtp.so libgstrtpmanager.so libgstsoup.so libgstisoff.so
"

SCANNER_REL=usr/libexec/gstreamer-1.0/gst-plugin-scanner

# Iterate one entry per line: the descriptions contain spaces.
each_critical() {
	printf '%s\n' "$CRITICAL_PLUGINS" | while IFS='|' read -r so why; do
		[ -n "$so" ] || continue
		each_critical_cb "$so" "$why"
	done
}

missing_critical() {
	each_critical_cb() { [ -f "$GST_PLUGINS_DIR/$1" ] || echo "$1"; }
	each_critical
}

verify() {
	_rc=0
	echo "GStreamer media stack in $ROOTFS"
	echo "---------------------------------------------------------------"
	report_missing() { echo "  MISSING $1  ($2)"; }
	each_critical_cb() { [ -f "$GST_PLUGINS_DIR/$1" ] || report_missing "$1" "$2"; }
	if [ -n "$(missing_critical)" ]; then
		each_critical
		_rc=1
	fi
	if [ -x "$ROOTFS/$SCANNER_REL" ]; then
		echo "  scanner  /$SCANNER_REL"
	elif [ -x "$GST_PLUGINS_DIR/gst-plugin-scanner" ]; then
		echo "  scanner  ${GST_PLUGINS_DIR#$ROOTFS}/gst-plugin-scanner"
	else
		echo "  MISSING  gst-plugin-scanner (plugin registry scan impossible)"
		_rc=1
	fi
	count=$(ls "$GST_PLUGINS_DIR"/*.so 2>/dev/null | wc -l | tr -d ' ')
	echo "  plugins  $count in ${GST_PLUGINS_DIR#$ROOTFS}"
	present=0; absent=""
	for so in $REPORT_PLUGINS; do
		if [ -f "$GST_PLUGINS_DIR/$so" ]; then
			present=$((present + 1))
		else
			absent="$absent ${so#libgst}"
		fi
	done
	echo "  decoders $present present"
	[ -z "$absent" ] || echo "  not built by ALT p11:$absent"
	[ "$_rc" = 0 ] || echo "  -> rootfs GStreamer stack is INCOMPLETE"
	return "$_rc"
}

if [ "${1:-}" = "--verify" ]; then
	verify
	exit $?
fi

need_install=0
missing=$(missing_critical) || :
[ -n "$missing" ] && need_install=1
[ -x "$ROOTFS/$SCANNER_REL" ] || [ -x "$GST_PLUGINS_DIR/gst-plugin-scanner" ] || need_install=1

if [ "$need_install" = 1 ]; then
	echo "Installing GStreamer $GST_VERSION media stack into the frozen rootfs"
	echo "  packages: $GST_PACKAGES"
	echo "  missing : $(printf '%s' "$missing" | tr '\n' ' ')"
	echo "---------------------------------------------------------------"
	mkdir -p "$CACHE"

	# Resolve the exact RPM filenames from the branch listing.  Do not hardcode
	# the release tag: ALT bumps -altN within a branch.
	listing="$CACHE/.listing-gst-$GST_VERSION"
	if [ -n "${ALT_LISTING:-}" ] && [ -s "$ALT_LISTING" ]; then
		cp "$ALT_LISTING" "$listing"
	elif [ ! -s "$listing" ]; then
		# ALT's front end negotiates broken HTTP/2; force HTTP/1.1.
		curl -fsSL $CURL_OPTS \
			"$MIRROR/p11/branch/aarch64/RPMS.classic/" -o "$listing" ||
			{ echo "ERROR: cannot list $MIRROR/p11/branch/aarch64/RPMS.classic/" >&2; exit 1; }
	fi

	rpms=""
	for pkg in $GST_PACKAGES; do
		fn=$(grep -oE "${pkg}-${GST_VERSION}-alt[0-9]+\.aarch64\.rpm" "$listing" | sort -u | tail -n 1)
		[ -n "$fn" ] || { echo "ERROR: no $pkg-$GST_VERSION RPM in the p11 branch" >&2; exit 1; }
		if [ ! -s "$CACHE/$fn" ]; then
			echo "  fetch $fn from $MIRROR"
			curl -fsSL $CURL_OPTS -o "$CACHE/$fn" \
				"$MIRROR/p11/branch/aarch64/RPMS.classic/$fn" ||
				{ echo "ERROR: download failed: $fn" >&2; exit 1; }
		fi
		rpms="$rpms $fn"
	done

	# Unpack inside the rootfs so ALT's own rpm2cpio (which understands the
	# current RPM signature format) handles the payload.
	REPO_ROOT="$REPO_ROOT" ./tools/alt.sh /bin/sh -c '
		set -e
		export LC_ALL=C
		cd /
		for fn in '"$rpms"'; do
			echo "  unpack $fn"
			rpm2cpio "/work/.cache-rpms/$fn" | cpio -idmu --no-absolute-filenames 2>/dev/null
		done
	'
fi

verify || exit 1

# Every plugin must be loadable with the libraries present in the rootfs.
# quick-sharun also drops plugins whose ldd shows a missing dependency, so a
# silent gap here would mean a silently decoder-less AppImage.
echo "Checking plugin linkage ..."
REPO_ROOT="$REPO_ROOT" ./tools/alt.sh /bin/sh -c '
	export LC_ALL=C
	export LD_LIBRARY_PATH=/usr/lib64
	cd /usr/lib64/gstreamer-1.0 || exit 0
	bad=0
	for p in *.so; do
		miss=$(ldd "$p" 2>/dev/null | grep "not found" | awk "{print \$1}" | paste -sd, -)
		if [ -n "$miss" ]; then
			echo "  UNLOADABLE $p -> $miss"
			bad=$((bad + 1))
		fi
	done
	echo "  $bad unloadable plugin(s) of $(ls *.so | wc -l)"
	[ "$bad" = 0 ]
'
