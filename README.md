# cinnamon-settings-daemon volume fix

This repo ships a one-shot script that rebuilds **cinnamon-settings-daemon** from your distribution’s source packages, applies a small patch to **media-keys volume stepping**, and installs the result.

## What the patch fixes

The embedded change adjusts how volume up/down steps are computed relative to **PulseAudio’s `PA_VOLUME_NORM`** (100%), instead of tying the step size to the hardware cap. That avoids the old behaviour where rounding the max down could make “volume down” misbehave near the top.

Optional step size (percent per key press) is controlled with **`VOLUME_STEP`** (see below).

## Prerequisites

1. **Debian/Ubuntu/Mint-style system** with `apt` and `cinnamon-settings-daemon` from the archive.
2. **Source repositories enabled**  
   - In Mint: *Software Sources* → enable **Source code repositories** (`deb-src` lines).  
   - Then: `sudo apt-get update`
3. **sudo** — the script asks for it at the start, then uses it for `apt-get`, build-deps, and install.
4. Disk space and time for a full package build (compiler, links, etc.).

**Note on `apt upgrade`:** When the archive publishes a **newer** `cinnamon-settings-daemon`, `apt upgrade` will replace your patched package with that official build (you lose the patch until you re-run `./install.sh`). The script does not pin or hold the package; it only reinstalls the official binary first so each run starts from a known mirror baseline, then rebuilds with the patch.

## Run

From this directory:

```bash
chmod +x install.sh
./install.sh
```

Custom step size (example: 5% per press):

```bash
VOLUME_STEP=5 ./install.sh
```

## After install

- **Log out and back in**, or **reboot**, so **`csd-media-keys`** loads the new binary.
- Only the rebuilt package is replaced; the rest of Cinnamon is unchanged.

## What the installer does (order)

1. Prompts for **sudo** up front.
2. **`apt-get update`** and checks **`deb-src`** is available.
3. **`apt-mark unhold`**, **`apt-get install`**, and **`--reinstall`** for `cinnamon-settings-daemon` so the running files match the archive (fixes a skewed prior local install before patching).
4. Installs build tools and **`apt-get build-dep`**.
5. **`apt-get source`** into the cache directory (fresh tree each run), **reverts any leftover patch** in that tree, applies the patch, sets **`VOLUME_STEP`**, **`debuild`**.
6. Copies the built `.deb` to **`/tmp`** with mode **644** and installs with **`apt-get install --allow-downgrades`** so APT’s `_apt` user can read the file (no “unsandboxed as root” / permission warning from paths under `$HOME`).

## Where work happens

- Default cache/build tree: `~/.cache/cinnamon-settings-daemon-patch/`
- Source is fetched with `apt-get source cinnamon-settings-daemon`, patched, then `debuild -b -uc -us`.

## Troubleshooting

### `No source package for cinnamon-settings-daemon`

Enable `deb-src` for your suites, run `sudo apt-get update`, and try again.

### `Packages were downgraded and -y was used without --allow-downgrades`

Older script versions hit this when the **installed** package had a **higher version number** than the **source** package you just built (common when archive binary and source versions are not in lockstep).  

Current `install.sh` passes **`--allow-downgrades`** so the local rebuild can replace the system package anyway. If you still use an old copy of the script, reinstall from this repo or add that flag to `apt-get install`.

### Patch did not apply

Upstream changed `do_sound_action()` in `csd-media-keys-manager.c`. Update the embedded diff in `install.sh` (`write_embedded_patch`) for the new code.

### Lintian errors when building (`bad-distribution`, `root-in-contact`, …)

Those come from **upstream** Debian metadata in the source package. They do not mean the compile failed; for personal/local installs they are usually safe to ignore.

### Build works but volume behaviour is unchanged

Confirm you restarted the session (or rebooted) and that Cinnamon is actually running the packaged **`csd-media-keys`** from `/usr/libexec` or `/usr/bin` as your distro lays out.

## Safety and trust

- Read `install.sh`: the only persistent change to upstream source is the embedded patch plus the **`VOLUME_STEP`** line edit.
- You are compiling **on your machine** from **your mirror’s** signed source package; the script does not download random binaries.

## Optional: only build, don’t install

Run the steps manually after the script applies the patch:

```bash
cd ~/.cache/cinnamon-settings-daemon-patch/cinnamon-settings-daemon-*/
debuild -b -uc -us
```

Then copy the `.deb` to a world-readable path under `/tmp`, `chmod 644`, and install:

```bash
cp /path/to/cinnamon-settings-daemon_*_YOURARCH.deb /tmp/csd-install.deb
chmod 644 /tmp/csd-install.deb
sudo apt-get install -y --allow-downgrades /tmp/csd-install.deb
```
