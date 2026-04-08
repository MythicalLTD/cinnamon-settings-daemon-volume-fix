#!/usr/bin/env bash
#
# One-shot: refresh APT, fetch latest cinnamon-settings-daemon from your mirrors,
# apply media-keys volume fix, build, install, optionally reboot.
#
# Enable "Source code repositories | deb-src" in Software Sources first.
#
# Optional: VOLUME_STEP=5 ./install.sh   (default: 2)
#
set -euo pipefail

SRC_PKG="${SRC_PKG:-cinnamon-settings-daemon}"
VOLUME_STEP="${VOLUME_STEP:-2}"
WORKDIR="${WORKDIR:-${HOME}/.cache/cinnamon-settings-daemon-patch}"
DEB_HOST_ARCH="$(dpkg --print-architecture)"
SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"

die() { echo "Error: $*" >&2; exit 1; }

run_sudo() {
  if [[ "${EUID:-}" -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

# APT/Wget use user _apt; .deb paths under $HOME are often unreadable — install from /tmp instead.
PATCH_FILE=""
INSTALL_DEB=""
cleanup() {
  rm -f "${PATCH_FILE:-}" "${INSTALL_DEB:-}"
}
trap cleanup EXIT

require_sudo() {
  if [[ "${EUID:-}" -eq 0 ]]; then
    return 0
  fi
  echo "==> Administrator access (sudo) is required for apt, build-deps, and package install."
  if ! sudo -n true 2>/dev/null; then
    echo "    You may be prompted for your password."
  fi
  sudo -v || die "sudo failed — cannot continue."
}

write_embedded_patch() {
  # Unified diff for patch -p1 from package source root.
  cat <<'PATCH_EOF'
diff --git a/plugins/media-keys/csd-media-keys-manager.c b/plugins/media-keys/csd-media-keys-manager.c
--- a/plugins/media-keys/csd-media-keys-manager.c
+++ b/plugins/media-keys/csd-media-keys-manager.c
@@ -879,7 +879,7 @@ do_sound_action (CsdMediaKeysManager *manager,
 	GvcMixerStream *stream;
         gboolean old_muted, new_muted;
         guint old_vol_pa, new_vol_pa, max_vol_pa;
-        gint vol_step_pa;
+        guint norm_vol_step;
         gint osd_vol, osd_max_vol;
         gboolean sound_changed;
 
@@ -908,18 +908,13 @@ do_sound_action (CsdMediaKeysManager *manager,
                 osd_max_vol = 100;
                 max_vol_pa = MIN ((guint) PA_VOLUME_NORM, PA_VOLUME_MAX);
         }
-        vol_step_pa = (max_vol_pa * ((double) VOLUME_STEP) / 100);
 
-        // Make the max volume divisible by our 5% step.
-        max_vol_pa = (max_vol_pa / vol_step_pa) * vol_step_pa;
-
-
-// The volume snaps to PA_VALUE_NORM when adjusting - this is done outside our control here,
-// And this messes up the 5% step: Below we try to always end up with a percent divisible by
-// VOLUME_STEP. We round up or down to the next closest, but have to give it an extra bump at the PA_VOLUME_NORM
-// threshold or else it gets stuck.
-#define CROSSING_PA_NORM(val,step)(val >= PA_VOLUME_NORM && val - step < PA_VOLUME_NORM || \
-                                   val <= PA_VOLUME_NORM && val + step > PA_VOLUME_NORM)
+        /* Step size in PA units: tie to PA_VOLUME_NORM (100%), not to max_vol_pa.
+         * Rounding max_vol_pa down to a multiple of the step (old behaviour) made the cap < NORM while
+         * PulseAudio still used NORM for 100%, which broke volume-down at the top. */
+        norm_vol_step = PA_VOLUME_NORM * (guint) VOLUME_STEP / 100;
+        if (norm_vol_step == 0)
+                norm_vol_step = 1;
 
         /* FIXME: this is racy */
         new_vol_pa = old_vol_pa = gvc_mixer_stream_get_volume (stream);
@@ -932,27 +927,18 @@ do_sound_action (CsdMediaKeysManager *manager,
                 new_muted = !old_muted;
                 break;
         case C_DESKTOP_MEDIA_KEY_VOLUME_DOWN:
-                if (old_vol_pa <= vol_step_pa) {
+                if (old_vol_pa <= norm_vol_step) {
                         new_vol_pa = 0;
                         new_muted = TRUE;
                 } else {
-                        if (old_vol_pa % vol_step_pa > 0 && !CROSSING_PA_NORM (old_vol_pa, vol_step_pa)) {
-                                new_vol_pa = (old_vol_pa / vol_step_pa * vol_step_pa);
-                        } else {
-
-                                new_vol_pa = (old_vol_pa / vol_step_pa * vol_step_pa) - vol_step_pa;
-                        }
+                        new_vol_pa = old_vol_pa - norm_vol_step;
                 }
                 break;
         case C_DESKTOP_MEDIA_KEY_VOLUME_UP:
                 new_muted = FALSE;
                 /* When coming out of mute only increase the volume if it was 0 */
                 if (!old_muted || old_vol_pa == 0) {
-                        if (old_vol_pa % vol_step_pa > 0 && !CROSSING_PA_NORM (old_vol_pa, vol_step_pa)) {
-                                new_vol_pa = MIN (old_vol_pa / vol_step_pa * vol_step_pa + vol_step_pa, max_vol_pa);
-                        } else {
-                                new_vol_pa = MIN (old_vol_pa / vol_step_pa * vol_step_pa + vol_step_pa, max_vol_pa);
-                        }
+                        new_vol_pa = MIN (old_vol_pa + norm_vol_step, max_vol_pa);
                 }
                 break;
         }
@@ -972,7 +958,7 @@ do_sound_action (CsdMediaKeysManager *manager,
         if (type == C_DESKTOP_MEDIA_KEY_VOLUME_DOWN && old_vol_pa == 0 && old_muted)
                 // This should bottom out at 0. At -1 (old value), the OSD doesn't show a bar.
                 osd_vol = 0;
-        else if (type == C_DESKTOP_MEDIA_KEY_VOLUME_UP && (old_vol_pa == max_vol_pa) && !old_muted)
+        else if (type == C_DESKTOP_MEDIA_KEY_VOLUME_UP && old_vol_pa >= max_vol_pa && !old_muted)
                 osd_vol = 100;
         else if (!new_muted)
                 osd_vol = CLAMP ((int) (100 * ((double) new_vol_pa / max_vol_pa)), 0, 100);
PATCH_EOF
}

require_sudo

echo "==> Updating package index (latest versions from your mirrors)..."
run_sudo apt-get update -qq || run_sudo apt-get update

echo "==> Latest ${SRC_PKG} in the archive:"
apt-cache policy "$SRC_PKG" | head -n 8 || true
if apt-cache showsrc "$SRC_PKG" &>/dev/null; then
  echo "    Source package:"
  apt-cache showsrc "$SRC_PKG" | grep -E '^(Package|Version):' | head -n 4
else
  die "No source package for ${SRC_PKG}. Enable 'Source code repositories' (deb-src), then: sudo apt-get update"
fi

echo "==> Restoring official ${SRC_PKG} from the archive (clean baseline, then we build the patch on matching source)..."
run_sudo apt-mark unhold "$SRC_PKG" 2>/dev/null || true
run_sudo apt-get install -y "$SRC_PKG"
# Reinstall overlays unpackaged/local changes while keeping the same version string from the mirror.
run_sudo apt-get install -y --reinstall "$SRC_PKG"

echo "==> Installing build tools and build-dependencies..."
run_sudo apt-get install -y build-essential devscripts fakeroot dpkg-dev debhelper
for _p in lib32z1 lib32ncurses-dev lib32ncurses6; do
  run_sudo apt-get install -y "$_p" 2>/dev/null || true
done
run_sudo apt-get build-dep -y "$SRC_PKG"

echo "==> Fetching latest ${SRC_PKG} source into ${WORKDIR} ..."
mkdir -p "$WORKDIR"
cd "$WORKDIR"
shopt -s nullglob
rm -rf "${SRC_PKG}-"*
rm -f "${SRC_PKG}"_*.dsc "${SRC_PKG}"_*.tar.xz "${SRC_PKG}"_*.tar.gz "${SRC_PKG}"_*.orig.tar.*
rm -f "${SRC_PKG}"_*_"${DEB_HOST_ARCH}.deb" "${SRC_PKG}"_*.changes "${SRC_PKG}"_*.buildinfo
shopt -u nullglob

apt-get source "$SRC_PKG"
SRC_DIR="$(find "$WORKDIR" -maxdepth 1 -type d -name "${SRC_PKG}-*" -print | sort | tail -1)"
[[ -n "${SRC_DIR:-}" && -d "$SRC_DIR" ]] || die "Source tree not found under ${WORKDIR}"

PATCH_FILE="$(mktemp)"
write_embedded_patch >"$PATCH_FILE"

cd "$SRC_DIR"
MK="plugins/media-keys/csd-media-keys-manager.c"
[[ -f "$MK" ]] || die "Missing ${MK}"

echo "==> Applying volume / media-keys patch..."
if patch -R -p1 --dry-run -f <"$PATCH_FILE" &>/dev/null; then
  echo "    Reverting existing patch, then re-applying..."
  patch -R -p1 <"$PATCH_FILE"
fi
if patch -p1 --dry-run -f <"$PATCH_FILE" &>/dev/null; then
  patch -p1 <"$PATCH_FILE"
else
  die "Patch did not apply — upstream changed do_sound_action(). Edit write_embedded_patch() in ${SCRIPT_PATH}."
fi

echo "==> Setting VOLUME_STEP=${VOLUME_STEP}"
grep -q '^#define VOLUME_STEP[[:space:]]' "$MK" || die "Missing #define VOLUME_STEP in ${MK}"
export VOLUME_STEP
perl -i -pe 's/^#define VOLUME_STEP\s+.*/#define VOLUME_STEP $ENV{VOLUME_STEP}           \/* percents for one volume button press *\//' "$MK"

echo "==> Building packages..."
debuild -b -uc -us

PARENT="$(dirname "$SRC_DIR")"
MAIN_DEB=
shopt -s nullglob
_debs=( "${PARENT}/${SRC_PKG}"_*_"${DEB_HOST_ARCH}".deb )
shopt -u nullglob
[[ "${#_debs[@]}" -ge 1 ]] || die "Built .deb not found in ${PARENT}"
MAIN_DEB="${_debs[0]}"

echo "==> Installing built package (from world-readable path so APT sandbox can read it) ..."
# Copy out of $HOME so user _apt can read the file (avoids "unsandboxed as root" / permission denied).
# Path must end in .deb or apt(8) rejects it: "Unsupported file … given on commandline".
INSTALL_DEB="$(mktemp -p /tmp "${SRC_PKG##*/}.XXXXXX" --suffix=.deb)"
cp "$MAIN_DEB" "$INSTALL_DEB"
chmod 644 "$INSTALL_DEB"
# Rebuilt .deb version may trail the archive binary; --allow-downgrades installs our patch build.
run_sudo apt-get install -y --allow-downgrades "$INSTALL_DEB"

trap - EXIT
cleanup
trap - EXIT

echo ""
echo "Installed patched ${SRC_PKG}. Log out and log in (or reboot) so csd-media-keys reloads."

if [[ ! -t 0 ]]; then
  echo "(Not a TTY — skipping reboot prompt.)"
  exit 0
fi

read -r -p "Reboot now? [y/N] " _reboot_ans || _reboot_ans=n
case "${_reboot_ans,,}" in
  y|yes) echo "Rebooting..."; run_sudo reboot ;;
  *)     echo "You can reboot later when ready." ;;
esac
