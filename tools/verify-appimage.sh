#!/bin/sh
# Assert that a freshly built AppImage can actually decode WebKit media.
#
# Regression this guards against: the AppImage shipped only gst-plugins-base and
# gst-plugins-bad (whatever WebKit's dependency closure happened to pull in),
# so libgstcoreelements.so, gst-plugin-scanner and every demuxer/decoder from
# gst-plugins-good, gst-plugins-ugly and gst-libav were absent. Telegram started
# normally but each WebProcess media load failed with
#   External plugin loader failed ... GST_PLUGIN_SCANNER
#   can't find typefind element, decodebin will not work
#
# Usage: tools/verify-appimage.sh <path/to/AppImage>
set -eu

RAW=${1:?usage: tools/verify-appimage.sh <path/to/AppImage>}
[ -f "$RAW" ] || { echo "ERROR: $RAW not found" >&2; exit 1; }
# Absolute path: extraction runs with a different working directory.
APPIMAGE=$(CDPATH= cd -- "$(dirname -- "$RAW")" && pwd)/$(basename -- "$RAW")

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

chmod +x "$APPIMAGE"
# Recent sharun builds use a dwarfs payload, where path-filtered extraction is a
# no-op, so fall back to a full extraction when the plugin dir does not appear.
extract() {
	rm -rf "$WORK/squashfs-root"
	(cd "$WORK" && "$APPIMAGE" --appimage-extract "$@" >/dev/null 2>&1) || return 1
	[ -d "$WORK/squashfs-root" ]
}
if ! extract 'lib/gstreamer-1.0/*' || [ ! -d "$WORK/squashfs-root/lib/gstreamer-1.0" ]; then
	if ! extract; then
		echo "ERROR: could not extract $APPIMAGE" >&2
		exit 1
	fi
fi
GST_DIR="$WORK/squashfs-root/lib/gstreamer-1.0"
[ -d "$GST_DIR" ] || { echo "ERROR: no lib/gstreamer-1.0 in the image" >&2; exit 1; }

rc=0
require() {
	for so in "$@"; do
		if [ -f "$GST_DIR/$so" ]; then
			printf '  ok      %s\n' "$so"
		else
			printf '  MISSING %s\n' "$so"
			rc=1
		fi
	done
}

echo "GStreamer media stack in $(basename "$APPIMAGE")"
echo "---------------------------------------------------------------"
# Core: without these decodebin cannot even be constructed.
require libgstcoreelements.so libgsttypefindfunctions.so libgstplayback.so \
	libgstapp.so libgstaudioconvert.so libgstaudioresample.so \
	libgstvolume.so libgstautodetect.so libgstpulseaudio.so \
	libgstvideoconvertscale.so
# Demuxers/decoders: voice notes (Ogg/Opus), video notes (MP4/H.264), WebM.
require libgstisomp4.so libgstmatroska.so libgstogg.so libgstvorbis.so \
	libgstopus.so libgstaudioparsers.so libgstlibav.so

# The out-of-process scanner is deployed as a hardlink to sharun, so check the
# executable bit rather than the file type.
if [ -x "$GST_DIR/gst-plugin-scanner" ]; then
	echo "  ok      gst-plugin-scanner"
else
	echo "  MISSING gst-plugin-scanner (plugin registry scan impossible)"
	rc=1
fi

count=$(ls "$GST_DIR"/*.so 2>/dev/null | wc -l | tr -d ' ')
echo "  plugins $count"
# A full ALT p11 stack is ~160 plugins; anything far below that means either a
# partial install or quick-sharun's pruned DEPLOY_GSTREAMER path was taken.
if [ "$count" -lt 120 ]; then
	echo "  WARNING: only $count plugins bundled (expected ~160); the AppImage is"
	echo "           probably missing gst-plugins-good/ugly/libav."
	rc=1
fi

[ "$rc" = 0 ] && echo "GStreamer media stack OK" || echo "GStreamer media stack INCOMPLETE"
exit "$rc"
