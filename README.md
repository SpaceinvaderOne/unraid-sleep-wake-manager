# Sleep & Wake Manager

An Unraid plugin that puts your server to sleep or shuts it down when nobody's using it, with scheduled wake alarms for when you need it again.

It watches for the things that mean your server is actually busy. Someone connected over SMB or SSH, a stream playing, disks working, a parity check running, a VM you've told it to respect. Once the checks you've enabled are clear and the idle countdown finishes, it takes the action you've chosen. Wake alarms and wake-on-LAN depend on your hardware, so test waking your server before relying on an unattended schedule.

This plugin continues the work of Ronald van den Berg, bonienl on the Unraid forums, who made a lot of excellent plugins for Unraid including the Dynamix S3 Sleep plugin that this one replaces. Ronald passed away in November 2025 and his plugin is no longer maintained.

I was honoured to know Ronald personally. He always had time for a question, however small, and he knew more about Unraid than just about anyone. Someone I looked up to.

Sleep & Wake Manager is a ground up rewrite that does the same job, and it'll import your old settings and offer to uninstall the old plugin for you.

## What it does

### Deciding when to sleep

- Sleep windows you paint onto a 24 hour strip, with a choice of Sleep, Shut down or Default for each window. Default follows **Execute function**.
- Each window can have its own idle time and days. Leave its idle box blank to use **Idle time before sleep**, so you can sleep after 15 quiet minutes during the day and shut down after 10 at night.
- When a shutdown window follows a sleep window, the running daemon can wake the server one shutdown idle period early. The ordinary countdown then aims to shut it down as that window opens. Activity still holds it awake. Untick **wake the server to shut it down** on that window to opt out; this switch over needs the daemon running.
- Watches array disks and each pool separately, so the pool holding your appdata need not hold the whole server awake.
- Network traffic thresholds, with a live reading next to the setting so you can see what your server actually does when idle.
- Open SMB files, SSH and telnet sessions, hosts that answer a ping, and processes you name.
- Streaming detection for Plex, Emby and Jellyfin, through each server's own API.
- Parity checks and rebuilds always block sleep; the mover blocks it too, unless you turn that off.
- Manual inhibit, from the web UI or from your own scripts, plus a settling period after each wake.

### Waking up again

- Several scheduled wake times, each with a label.
- Sets a wake alarm ahead of selected Unraid jobs, such as the mover or a scheduled parity check.
- **Safety wake after** sets an extra wake alarm after the number of hours you choose, even without a scheduled wake time. It's off by default (0). It applies after shutdown too, if your board supports RTC wake from power off. Setting it to 0 turns off only this alarm. Scheduled wake times, task alarms and wakes before shutdown windows still apply.
- Wake-on-LAN, with the plugin setting the option on every network port for you, including a port cabled only for waking. The readiness check tells you which port's address to send the magic packet to.
- Relays a magic packet to other devices when it wakes, so a NAS and its backup target can come up together.

### Around the sleep

- Per-VM handling: pause the VM, shut it down, or let it block sleep entirely. VMs with passed-through hardware default to blocking, because that hardware rarely survives a host sleep.
- NVIDIA driver handling for cards that won't resume properly with the driver loaded. Before sleeping, the plugin stops containers using the card, switches off persistence mode and unloads the driver. After waking it loads the driver again and restarts those containers. If the driver won't unload, it cancels the sleep.
- Restarts containers you name after waking. Database engines and VPN clients are the ones that usually dislike being suspended.
- Your own scripts before sleep and after wake, with a script before sleep able to cancel it by returning a nonzero exit code.

### Knowing what it is doing

- A Status tab showing every condition and exactly which one is holding the server awake right now.
- A Report tab that goes day by day: when the server slept, and on the nights it didn't, what kept it awake or why the sleep failed.
- A readiness check for S3 sleep support, the wake alarm and wake-on-LAN settings, with advice on what to check in the BIOS.
- Energy and money saved, in your own currency, with a projection of what your schedule should save.
- A Guide tab with setup advice for different kinds of server, and copy-ready commands for waking this particular machine.

## Installing

The plugin isn't listed in Community Apps yet. Once a public release is available, go to **Plugins → Install Plugin** and paste this URL.

```text
https://raw.githubusercontent.com/SpaceinvaderOne/unraid-sleep-wake-manager/main/unraid-plugin/sleep.wake.manager.plg
```

Requires Unraid 7.0 or newer.

## Coming from Dynamix S3 Sleep

Install this plugin alongside the old one. It'll spot that the old one is there and offer to bring your settings across, then offer to uninstall it for you using Unraid's own plugin manager.

The old plugin's excluded hours become sleep windows. If your old hours weren't one continuous block you get several windows, rather than something approximate that quietly loses a couple of hours.

While both are installed you'll only see the old one's Sleep button on the Array Operation page, so there aren't two of them. This one takes over once the old plugin's gone.

## Inhibiting sleep from your own scripts

The daemon reads a single file, so anything on your server can hold sleep off without going near the web UI.

```text
/var/run/sleep.wake.manager/inhibit
```

- A Unix timestamp in that file inhibits sleep until that moment.
- A `0` inhibits sleep until the file is removed.
- Deleting the file releases the inhibit.

The plugin writes a second word after the timestamp naming what set the inhibit, so
the Status tab can tell an automatic hold-off apart from one you asked for. Your
scripts can ignore that and write a bare timestamp; it reads as a manual inhibit.

The daemon's own command line wraps this if you'd rather. It isn't on your PATH, so call it by its full path.

```bash
swm=/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake

$swm inhibit 30       # hold sleep off for 30 minutes
$swm inhibit hold     # hold sleep off until released
$swm inhibit release  # release it
```

These commands report state or run checks without requesting sleep.

```bash
$swm status      # what the daemon currently thinks, as JSON
$swm check       # evaluate every condition once and print the result
$swm ready       # can this machine sleep and wake at all
$swm media-test  # check the configured streaming servers respond
```

## Machine integration (schema 1)

A remote controller can request sleep over SSH. There are five verbs under
`integration`, each printing one JSON object on stdout, with diagnostics on
stderr. Replies include `schemaVersion` and machine readable `code` values
alongside the explanation.

```bash
$swm integration info                 # capabilities, mode and schedule
$swm integration status               # live state, countdown and next action
$swm integration preflight            # evaluate a manual sleep, change nothing
$swm integration request-sleep        # ask for S3 suspend; returns at once
$swm integration request-status ID    # track it (or "latest")
```

- `request-sleep` always requests S3 suspend, never shutdown, whatever the
  automatic mode or window action. `manualShutdown` is `false` in schema 1.
- An `accepted` reply doesn't mean the server's asleep yet. Poll
  `request-status` with its request ID or `latest` to follow preparation and
  the result after waking. A refusal or failure includes a reason; losing the
  SSH connection alone doesn't prove a successful suspend.
- Only one sleep or shutdown operation can run at a time. A second request
  returns `operation_in_progress` while another operation owns the lock.
- A parity, rebuild or clear operation, a `SUSPENDED` or `UNAVAIL` ZFS pool,
  a blocking VM policy or an active inhibit refuses the integration request.
  These checks run again before suspend. Other activity checks can appear as
  warnings that an explicit request may pass.

## Building from source

The payload is under `source/sleep.wake.manager/usr`, laid out exactly as it
installs. Nothing is compiled or minified. The following builds a local test
package without changing the checkout or needing separate packaging tools.

Use Bash, Python 3, GNU tar and xz on Linux. Run this from the repository root.
Node.js and PHP are needed for their parts of the test suite; check the test
output for skipped suites before trusting a build.

```bash
set -e
bash tests/run.sh
stage=$(mktemp -d /tmp/sleepwake-build.XXXXXX)
version=$(date +%Y.%m.%d.%H%M)
export stage version
cp -R source/sleep.wake.manager/usr "$stage/usr"
payload="$stage/usr/local/emhttp/plugins/sleep.wake.manager"
printf '%s\n' "$version" > "$payload/VERSION"
find "$payload" -type f \
  \( -path '*/scripts/*' -o -path '*/event/*' -o -name '*.sh' \) -exec chmod 755 {} +
find "$payload" -type f \
  ! -path '*/scripts/*' ! -path '*/event/*' ! -name '*.sh' -exec chmod 644 {} +
package="sleep.wake.manager-$version-x86_64.txz"
tar -C "$stage" --owner=0 --group=0 \
  --exclude=.gitkeep --exclude=.DS_Store --exclude='._*' --exclude=.AppleDouble \
  -cJf "$stage/$package" usr
python3 - <<'PY'
import hashlib
import os
from pathlib import Path
import re

stage = Path(os.environ['stage'])
version = os.environ['version']
package = f'sleep.wake.manager-{version}-x86_64.txz'
md5 = hashlib.md5((stage / package).read_bytes()).hexdigest()
text = Path('unraid-plugin/sleep.wake.manager-portable.plg').read_text()
old_version = re.search(r'<!ENTITY version\s+"([^"]+)"', text).group(1)
text = text.replace(old_version, version)
text = re.sub(r'<!ENTITY MD5\s+"[^"]+">', f'<!ENTITY MD5 "{md5}">', text)
(stage / 'sleep.wake.manager.plg').write_text(text)
print(f'Build files: {stage}')
print(f'Package: {package}')
print(f'MD5: {md5}')
PY
```

Don't reuse a version number when testing a different package. The timestamp
includes minutes, so wait until the next minute if you're rebuilding straight
away. The generated manifest keeps the public update URL; it isn't a separate
update channel for your fork.

On your Unraid server, create the exact staging folder the portable manifest
expects.

```bash
mkdir -p /boot/sleep.wake.manager-install
```

Copy the generated manifest and package into that folder. Before installing,
run the following on the server and compare its result with the MD5 printed by
the build. Replace the version placeholder with your package's version. The
portable installer doesn't verify a newly copied local package for you.

```bash
version='YYYY.MM.DD.HHMM'
md5sum "/boot/sleep.wake.manager-install/sleep.wake.manager-$version-x86_64.txz"
```

The package must keep
its full name, `sleep.wake.manager-<version>-x86_64.txz`, matching the manifest's
`LOCAL` entry. The script names the manifest `sleep.wake.manager.plg` so an
installation over an existing release uses the same plugin registration.
Install it using the absolute path.

```bash
plugin install /boot/sleep.wake.manager-install/sleep.wake.manager.plg
/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake version
```

Check that the reported version matches your build. Installing over the top
keeps your settings. Don't remove the plugin first: removal deletes its settings
and saved energy total. The installer caches the package on flash for reboot,
so the staging copies can be deleted after you've verified the install.

## Licence

GPL-2.0. See [LICENSE](LICENSE).

Continues the work of Ronald van den Berg (bonienl), with thanks.
