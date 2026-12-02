<div align="center">

# Telegram Desktop AppImage — aarch64 🐧

[![CI Build Status](https://github.com/kkstone/telegram-appimage-aarch64/actions/workflows/appimage.yml/badge.svg)](https://github.com/kkstone/telegram-appimage-aarch64/actions/workflows/appimage.yml)
[![Latest Release](https://img.shields.io/github/v/release/kkstone/telegram-appimage-aarch64?label=release&color=blue)](https://github.com/kkstone/telegram-appimage-aarch64/releases/latest)

<p align="center">
  <img src="https://raw.githubusercontent.com/telegramdesktop/tdesktop/refs/heads/dev/Telegram/Resources/art/icon128.png" width="128" />
</p>

**64-bit ARM · AppImage only · WebKit2GTK-4.0 · self-updating**

</div>

---

## What this is

A single-file, self-contained Telegram Desktop AppImage for 64-bit ARM Linux,
built from ALT Linux p11 libraries and packed with [quick-sharun][sharun].

Everything the application needs (Qt 6, WebKit2GTK-4.0, GStreamer, GnuTLS,
libsoup2, the WebKit injected bundle) lives inside the image. Nothing is
installed on the host: no deb, no `/opt` payload, no system packages.

The image is assembled from the distribution's own binaries — no library is
patched, replaced or copied over after deployment. The only modifications are
path fix-ups that are required for the application to work outside its
original root filesystem (see [Runtime fix-ups](#runtime-fix-ups)).

## Run it

Grab the AppImage from the [latest release][latest] and start it:

```sh
chmod +x Telegram-<version>-anylinux-aarch64.AppImage
./Telegram-<version>-anylinux-aarch64.AppImage
```

Requirements: an aarch64 Linux system with a graphical session (X11 or
Wayland) and a working OpenGL or GLES stack. FUSE 2 is needed for the
one-step launcher; without it, `--appimage-extract-and-run` works too.

The AppImage embeds this repository as its zsync update source, so a newer
build can be pulled in place:

```sh
./Telegram-<version>-anylinux-aarch64.AppImage --appimage-update
```

## What is inside

| Component | Notes |
| :--- | :--- |
| Telegram Desktop | Latest `telegram-desktop` from the ALT Linux p11 mirror |
| Toolkit | Qt 6 + WebKit2GTK-**4.0** only (4.1 / 6.0 ABIs are removed) |
| Media | Full GStreamer stack: core elements, plugin scanner, good / ugly / libav decoders |
| TLS | GnuTLS with a CA bundle resolved at runtime from the host |
| Audio | PipeWire and PulseAudio back ends |
| Size | ~250 MB compressed; the image is intentionally "fat" so it runs unmodified on hosts with older system libraries |

## Runtime fix-ups

These are small, deliberate patches; without them the application would not
start outside its build root:

- **GnuTLS trust store** — ALT hard-codes `/usr/share/ca-certificates/ca-bundle.crt`
  as the only system trust source. `tools/patch_gnutls_ca.py` rewrites that path
  to a symlink that resolves to the host bundle (falling back to the bundled copy),
  otherwise WebKit mini-apps fail with "Unacceptable TLS certificate".
- **libpsl public-suffix data** — same problem for `libpsl`; the `.dafsa` file is
  shipped and patched in (`tools/patch_psl_path.py`).
- **GStreamer plugin scanner** — WebKit scans plugins out of process. The scanner
  is deployed to `shared/bin` and `GST_PLUGIN_SCANNER` points at it, otherwise
  every media load degrades to in-process scanning and fails with
  `can't find typefind element, decodebin will not work`.
- **HiDPI cursor, audio back end, TLS/proxy environment** — three hooks that adapt
  the runtime to the host desktop.
- **Unreachable library pruning** — `tools/prune_sos.py` drops shared objects that
  nothing can reach, while keeping every `dlopen` plugin directory intact.

## Build from source

The build runs inside a frozen ALT Linux p11 aarch64 root filesystem, driven by
a bubblewrap wrapper (`tools/alt.sh`). On an aarch64 host:

```sh
sh ./get-dependencies.sh          # unpack rootfs, install GStreamer stack, fetch the Telegram RPM
./tools/alt.sh sh -c 'export LC_ALL=C; /work/make-appimage.sh'   # build the AppImage
./tools/verify-appimage.sh dist/*.AppImage                       # media-stack gate
```

`get-dependencies.sh` also accepts `ALT_MIRROR=<base url>` to skip mirror
probing, and can be re-run at any time — it is idempotent.

### Frozen rootfs snapshot

ALT has dropped `libwebkit2gtk4.0` from all current repositories (only 4.1 and
6.0 remain), so the WebKit2GTK-4.0 closure is kept as a 467 MiB snapshot. It is
not stored in this repository — it would consume the whole Git LFS quota — and
is fetched by object id from the public LFS store of the repository that
maintains it:

```sh
SNAPSHOT_SOURCE=owner/repo      # repository hosting the snapshot (required)
SNAP_OID=<sha256>               # snapshot object id (defaults to the current one)
SNAP_SIZE=<bytes>               # object size in bytes
SNAP_URL=<direct url>           # alternative: download it from anywhere
```

In CI the value comes from the `SNAPSHOT_SOURCE` repository variable (Settings →
Secrets and variables → Actions → Variables). To become fully independent, upload
the snapshot to a release of your own repository — release assets do not use LFS
quota — and point `SNAP_URL` at it.

### Mirror selection

`tools/alt-mirror.sh` probes the mirrors listed on
[mirmon.altlinux.org/p11](https://mirmon.altlinux.org/p11.html) with ranged
requests and picks the fastest one. The Moscow origin throttles CI to roughly
30 KB/s, so it is only used as a last resort. The choice is cached in
`.cache-rpms/.alt-mirror`.

## Automated builds

[`.github/workflows/appimage.yml`](.github/workflows/appimage.yml) runs every day
at **03:40 (UTC+8)** — cron `40 19 * * *` UTC — and does:

1. ask the ALT p11 mirror for the newest `telegram-desktop` version
   (pkgs.org first, mirror directory listing as a fallback);
2. **stop there if that version was already released** — a build only happens
   when upstream publishes something new, or when the workflow is started
   manually;
3. build the AppImage and gate it on the GStreamer media stack;
4. publish release `v<version>` with the `.AppImage` and its `.zsync`;
5. commit the new version back into `LATEST_VERSION`.

A failed version lookup never fails the pipeline: the last known version is
reused and the build is simply skipped.

## Credits

- [pkgforge-dev/Telegram-AppImage](https://github.com/pkgforge-dev/Telegram-AppImage) — original build recipe.
- [VHSgunzo/sharun][sharun], [quick-sharun](https://github.com/pkgforge-dev/Anylinux-AppImages) — portable runtime layer.
- ALT Linux p11 — library stack.

Licensed under MIT (see [LICENSE](LICENSE)).

[sharun]: https://github.com/VHSgunzo/sharun
[latest]: https://github.com/kkstone/telegram-appimage-aarch64/releases/latest
