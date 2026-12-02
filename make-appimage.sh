#!/bin/sh
# Build the aarch64 Telegram AppImage entirely from ALT Linux p11 libraries,
# with only the WebKit2GTK-4.0 stack (no 4.1 / 6.0 ABI).
#
# Every shared library in the image is deployed as-is from the build rootfs:
# nothing is copied over it or substituted afterwards.
set -eu

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
export REPO_ROOT
cd "$REPO_ROOT"

ARCH=$(uname -m)
VERSION=$(cat LATEST_VERSION)
export ARCH VERSION
export APPDIR=./AppDir
export OUTPATH=./dist
export ADD_HOOKS="self-updater.hook"
export UPINFO="gh-releases-zsync|${GITHUB_REPOSITORY:-kkstone/telegram-appimage-aarch64}|latest|*$ARCH.AppImage.zsync"
export ICON=/work/icon256.png
export DESKTOP=/work/telegram.desktop
export DEPLOY_OPENGL=1
export DEPLOY_PIPEWIRE=1
# WebKit renders every voice note / video note / mini-app media element through
# GStreamer. quick-sharun's default (=DEPLOY_GSTREAMER) deploys a *pruned* set:
# it deletes ~10 plugin files up front and any plugin whose ldd shows a missing
# dependency, which is how the demuxer/decoder coverage silently disappeared.
# ALL keeps the complete element set from the rootfs (core + base + good + ugly
# + libav) and, importantly, also deploys the out-of-process gst-plugin-scanner.
export DEPLOY_GSTREAMER_ALL=1
export LIB_DIR=/usr/lib64
export WEBKIT2GTK_DIR=/usr/libexec/webkit2gtk-4.0
export DEPLOY_WEBKIT2GTK=1
export APPIMAGETOOL=/work/appimagetool
export I_WANT_FAT_APPIMAGE=1

rm -rf "$APPDIR"
mkdir -p "$APPDIR"
tar -xf /work/sharun+helper-libs-aarch64.tar -C "$APPDIR" sharun dash dash-COPYING 2>/dev/null || true
chmod +x "$APPDIR"/sharun "$APPDIR"/dash 2>/dev/null || true

# quick-sharun looks for its helper tarball in $TMPDIR. Seed it from the copy
# shipped in this repo so the build is fully offline (CI runners block some
# GitHub release downloads; the tarball checksum still gets verified).
_TMPDIR=${TMPDIR:-/tmp}
cp /work/sharun+helper-libs-aarch64.tar "$_TMPDIR/sharun+helper-libs-aarch64.tar" 2>/dev/null || :
# Also seed appimagetool and cross-libc-dlopen so the build needs no network.
[ -f /work/appimagetool ] && cp /work/appimagetool "$_TMPDIR/appimagetool" 2>/dev/null || :
chmod +x "$_TMPDIR/appimagetool" 2>/dev/null || :
[ -f /work/cross-libc-dlopen-aarch64.tar ] && \
	cp /work/cross-libc-dlopen-aarch64.tar "$_TMPDIR/cross-libc-dlopen-aarch64.tar" 2>/dev/null || :

# Deploy Telegram + only the WebKit2GTK-4.0 ABI. libsoup 2.4 and ICU are
# pulled in recursively by quick-sharun's ldd closure.
quick-sharun \
	/usr/bin/Telegram \
	/usr/lib64/libjpeg.so.62 \
	/usr/lib64/libcap.so.2 \
	/usr/lib64/libwebkit2gtk-4.0.so.37 \
	/usr/lib64/libjavascriptcoregtk-4.0.so.18 \
	/usr/lib64/libsoup-2.4.so.1 \
	/usr/lib64/webkit2gtk-4.0/injected-bundle/libwebkit2gtkinjectedbundle.so
echo 'DESKTOPINTEGRATION=0' >> "$APPDIR"/.env

# Map rewritten /usr/lib64 and /usr/libexec prefixes into the bundled lib dir
# so injected-bundle and helper paths resolve inside the AppImage sandbox.
for hook in "$APPDIR"/bin/*path-mapping*.hook; do
	[ -f "$hook" ] || continue
	cat >> "$hook" <<'HOOK'

# Map rewritten /usr/lib64 and /usr/libexec prefixes into the bundled lib.
# WebKitGTK hardcodes /usr/lib64/<abi>/injected-bundle/...; quick-sharun leaves
# the "64"/"exec" suffix behind on the random /tmp path.
if [ -n "$_tmp_lib" ]; then
	LC_ALL=C ln -sfn "$APPDIR"/lib /tmp/"$_tmp_lib"64 || :
	LC_ALL=C ln -sfn "$APPDIR"/lib /tmp/"$_tmp_lib"exec || :
fi
HOOK
done

# HiDPI cursor, audio backend, TLS/proxy, GStreamer + public-suffix hooks.
cp /work/cursor-dpi.hook "$APPDIR"/bin/07-cursor-dpi.hook
cp /work/audio-backend.hook "$APPDIR"/bin/08-audio-backend.hook
cp /work/tls-proxy.hook "$APPDIR"/bin/09-tls-proxy.hook
cp /work/media-psl.hook "$APPDIR"/bin/09-media-psl.hook
chmod +x "$APPDIR"/bin/0{7,8,9}-*.hook
mkdir -p "$APPDIR"/share/pipewire "$APPDIR"/bin
cp /work/pipewire-client.conf "$APPDIR"/share/pipewire/client.conf
cp /work/alsoft.conf "$APPDIR"/bin/alsoft.conf

# GnuTLS trust store: ALT hard-codes its CA bundle path; patch it to the
# /tmp symlink that 09-tls-proxy.hook maintains.
mkdir -p "$APPDIR"/share/ca-certificates
cp /work/ca-bundle.crt "$APPDIR"/share/ca-certificates/ca-bundle.crt
for f in "$APPDIR"/lib/libgnutls.so.*; do
	[ -f "$f" ] || continue
	python3 /work/tools/patch_gnutls_ca.py "$f"
done

# libsoup soup-tld public-suffix data: ALT hard-codes the path; patch libpsl
# and ship the .dafsa that 09-media-psl.hook symlinks to.
mkdir -p "$APPDIR"/share/publicsuffix
cp /work/public_suffix_list.dafsa "$APPDIR"/share/publicsuffix/public_suffix_list.dafsa
for f in "$APPDIR"/lib/libpsl.so.*; do
	[ -f "$f" ] || continue
	python3 /work/tools/patch_psl_path.py "$f"
done

# GStreamer: fail fast if the rootfs is missing the media stack instead of
# shipping a silently broken AppImage. quick-sharun copies the whole plugin
# directory (DEPLOY_GSTREAMER_ALL) plus the plugin scanner, so nothing is
# hand-picked here any more -- an earlier revision copied just two plugin files
# (autodetect/pulseaudio) by hand, which left coreelements and the scanner out
# and made every WebProcess media load fail with
#   External plugin loader failed ... GST_PLUGIN_SCANNER
#   can't find typefind element, decodebin will not work
GST_PLUGINS_DIR=/usr/lib64/gstreamer-1.0
for plug in libgstcoreelements.so libgsttypefindfunctions.so libgstplayback.so \
	    libgstisomp4.so libgstmatroska.so libgstaudioparsers.so libgstlibav.so; do
	if [ ! -f "$GST_PLUGINS_DIR/$plug" ]; then
		{
			echo "ERROR: $GST_PLUGINS_DIR/$plug is missing from the build rootfs."
			echo "       The GStreamer media stack is incomplete, so WebKit voice/"
			echo "       video playback would break at runtime."
			echo "       Fix: ./tools/install-gst-stack.sh   (get-dependencies.sh runs"
			echo "       it automatically; a stale frozen snapshot is the usual cause)."
		} >&2
		exit 1
	fi
done

# Hard requirement: remove every other WebKit ABI before pruning.
rm -f "$APPDIR"/lib/libwebkitgtk-6.0.so* \
      "$APPDIR"/lib/libjavascriptcoregtk-6.0.so* \
      "$APPDIR"/lib/libwebkit2gtk-4.1.so* \
      "$APPDIR"/lib/libjavascriptcoregtk-4.1.so*
rm -rf "$APPDIR"/lib/webkitgtk-6.0 "$APPDIR"/lib/webkit2gtk-4.1

# Drop unreachable shared libraries (dlopen plugin dirs are preserved).
python3 /work/tools/prune_sos.py "$APPDIR" \
	--keep-list /work/telegram-runtime-libs.txt --apply > /work/prune.log

quick-sharun --make-appimage

# Sanity check: only the 4.0 WebKit ABI is left in the final image.
find "$APPDIR"/lib -maxdepth 1 \( -iname '*webkit*' -o -iname '*javascriptcore*' \) \
	| grep -vE '4\.0' && { echo "ERROR: non-4.0 WebKit library found" >&2; exit 1; } || :

[ -s "$APPDIR"/lib/libEGL.so.1.1.0 ] || { echo "ERROR: libEGL missing from the AppDir" >&2; exit 1; }
echo "libEGL.so.1.1.0: $(wc -c < "$APPDIR"/lib/libEGL.so.1.1.0) bytes, md5 $(md5sum "$APPDIR"/lib/libEGL.so.1.1.0 | cut -d' ' -f1)"

# Sanity check: the GStreamer media stack really made it into the AppDir.
# This is the regression that produced "can't find typefind element".
for plug in libgstcoreelements.so libgsttypefindfunctions.so libgstplayback.so \
	    libgstapp.so libgstisomp4.so libgstmatroska.so libgstaudioparsers.so \
	    libgstautodetect.so libgstpulseaudio.so libgstlibav.so; do
	if [ ! -f "$APPDIR/lib/gstreamer-1.0/$plug" ]; then
		echo "ERROR: $plug was not deployed into the AppDir" >&2
		exit 1
	fi
done
if ! find "$APPDIR"/lib -maxdepth 2 -name 'gst-plugin-scanner' | grep -q .; then
	echo "ERROR: gst-plugin-scanner was not deployed; the WebProcess plugin" >&2
	echo "       registry will be empty at runtime." >&2
	exit 1
fi
echo "GStreamer: $(ls "$APPDIR"/lib/gstreamer-1.0/*.so | wc -l) plugins + plugin scanner deployed"
echo "AppImage built at: $OUTPATH"
