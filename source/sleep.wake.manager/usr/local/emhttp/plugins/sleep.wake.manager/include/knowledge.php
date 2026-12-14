<?PHP
/* The assistant's knowledge: facts about this plugin, written for a model.
 *
 * Deliberately NOT the user Guide. The Guide teaches - prose, reassurance,
 * context - and every token of that costs prefill time on a 12 GB card and
 * distracts a small model into quoting tone instead of extracting facts. This
 * file is the same knowledge at maximum density: one line per fact, no
 * narrative. The target is a 7-8B model on a 3060, so terseness is a
 * requirement, not a style.
 *
 * The wake commands are the one piece shared with the user-facing Guide -
 * facts once, rendered twice - because commands maintained in two places WILL
 * drift. */

/* Per-OS wake commands. __MAC__ is substituted by the caller: the Guide fills
 * it per-NIC for people, the knowledge text fills the first real MAC for the
 * assistant, and the masked export leaves the placeholder with a pointer. */
function swm_wake_commands() {
  return [
    'Linux'   => "wakeonlan __MAC__   (or: etherwake __MAC__)",
    'macOS'   => "python3 -c \"import socket;m='__MAC__'.replace(':','');s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM);s.setsockopt(socket.SOL_SOCKET,socket.SO_BROADCAST,1);s.sendto(bytes.fromhex('ff'*6+m*16),('255.255.255.255',9))\"",
    'Windows' => "powershell: \$m='__MAC__' -replace '[:-]';\$t=[byte[]](0..5|%{[Convert]::ToByte(\$m.Substring(\$_*2,2),16)});\$p=[byte[]]((,0xFF*6)+(\$t*16));\$u=New-Object Net.Sockets.UdpClient;\$u.Connect([Net.IPAddress]::Broadcast,9);\$u.Send(\$p,\$p.Length)|Out-Null",
    'Phone'   => "any 'Wake on LAN' app: enter the MAC, broadcast 255.255.255.255, port 9",
  ];
}

/* One dense line per setting row. Same labels as the Settings page and the
 * summary - a test holds all three together, so a renamed control breaks the
 * build instead of quietly orphaning its explanation. */
function swm_knowledge_settings() {
  return [
    'Execute function' => "Disabled | Sleep (S3 suspend-to-RAM) | Shutdown (full power-off) | Monitor (runs every check for 1-7 days, records when it WOULD have slept or shut down, never acts - for safe trial). Sleep/Shutdown here is the DEFAULT action; any sleep window may override it.",
    'Sleep allowed during' => "the schedule window(s), HH:MM-HH:MM. A window belongs to the day it STARTS on: 23:00-09:00 on Friday runs into Saturday morning. Outside every window sleep is never attempted. Each window may carry its own action (sleep or shut down), its own idle minutes, and - for a shutdown window - whether a sleeping server is woken one idle-time before it opens so the ordinary countdown can shut it down on time (on by default).",
    'Wake the server automatically' => "up to 4 RTC alarm times; at sleep the next upcoming one is programmed into the hardware clock. Optional label per time.",
    'Minimum useful sleep' => "if the next programmed wake is closer than this many minutes, the sleep is skipped - suspending for minutes is worse than staying up.",
    'Safety wake after' => "an extra hardware clock (RTC) alarm this many hours after sleep or shutdown. Off by default (0). Saved values stay unchanged. 0 disables only this alarm; scheduled wake times, task wakes and wakes before shutdown windows still apply. Waking depends on motherboard support and BIOS settings, including support for waking from shutdown.",
    'Never sleep during' => "parity operations always block (not configurable). The mover can be unticked.",
    'Wake in time for' => "wakes ahead of ticked Unraid schedules (mover, parity check...) by the lead time, so a sleeping server never misses them.",
    'Wake lead time' => "minutes of head start before a scheduled task the server wakes for.",
    'Idle time before sleep' => "the countdown: everything must stay quiet this many minutes. Gates freeze it; activity checks reset it to the start.",
    'Wait for array disk inactivity' => "yes | yes-except-listed-disks | no. Idle means spun down and/or no reads/writes depending on 'How disk activity is detected'.",
    'Disks to ignore' => "array slots excluded from the disk check; the server may suspend while an ignored disk is being written to. Keyed by slot, so a rebuilt replacement disk stays excluded.",
    'Wait for pool inactivity' => "tick pools (usually SSDs) that must be idle; judged by read/write counters since SSDs do not spin down.",
    'Also monitor unassigned disks' => "extra non-array disks that must also be idle.",
    'Network must be quieter than' => "KB/s threshold on one interface; a 3-minute average above it FREEZES the countdown (gate). Must be set ABOVE the measured floor or sleep is impossible. Empty = network never blocks.",
    'Stay awake while users are connected' => "SSH/telnet sessions, local console logins, open SMB files (files in use - a merely mounted share does not count). These RESET the countdown.",
    'Stay awake while these hosts respond' => "ping targets; any reply resets the countdown (e.g. keep the server up while a desktop is on).",
    'Stay awake while these processes run' => "process name patterns checked with pgrep; a match freezes the countdown.",
    'Stay awake while media is streaming' => "asks Plex/Emby/Jellyfin for ACTIVE playback sessions via their APIs; an idle open app does not count. An unreachable media server never blocks sleep.",
    'VM handling' => "ignore (VMs never considered) | block (any running VM blocks sleep) | per VM: each VM gets pause (suspend+resume, clock resynced via guest agent), shutdown (stopped before sleep, started after wake), or block. VMs with passed-through hardware default to block.",
    'NVIDIA GPU sleep fix' => "host-owned NVIDIA cards usually wedge over suspend. This stops GPU containers, unloads the nvidia driver before sleep, reloads it and restarts those containers after wake. It does nothing on a shutdown. Its failure mode setting: cancel sleep, or sleep anyway.",
    'Run these user scripts before sleep' => "User Scripts plugin scripts run before sleeping; conditions keep being watched and the sleep is abandoned if the server becomes busy while they run.",
    'Tell me if a script runs longer than' => "notification threshold for long pre-sleep scripts.",
    'Give up on scripts after' => "hard ceiling; past it the sleep attempt is abandoned.",
    'Custom script before sleep' => "inline script; its failure cancels the sleep or not, per 'If the script fails'. Timeout applies.",
    'Wake other devices when sleeping' => "sends wake-on-LAN magic packets to listed MACs as this server goes down.",
    'Restart these containers after waking' => "containers that never survive suspend (databases, VPNs) get restarted on wake.",
    'Run these user scripts after waking' => "post-wake User Scripts, run detached.",
    'Custom script after wake' => "inline script run after resume.",
    'Wake other devices after waking' => "magic packets sent to listed MACs after this server wakes.",
    'Network' => "after wake: restart autonegotiation and/or renew DHCP - fixes NICs that come back without a link.",
    'Check the server came back properly' => "post-wake health check: waits for a routable address, verifies restarted containers are running, notifies on problems.",
    'Hold-off after wake' => "minutes after waking during which sleep is inhibited, so the server never bounces straight back down.",
    'Server power draw' => "watts idle and asleep, used only for the energy-saved figures.",
    'Electricity price' => "cost per kWh with its currency; multiplied by the energy saved to price the sleep. Savings = (idle watts - sleep watts) x hours asleep x price.",
    'How disk activity is detected' => "spin state (sdspin), read/write counters, or both. Counters-only suits disks that never spin down.",
    'Wake-on-LAN' => "the ethtool wol flags armed on every physical NIC at daemon start and before each sleep (default g = magic packet). The packet must go to the MAC of a port that is cabled and armed; the readiness check names them.",
    'Ollama assistant (experimental)' => "this assistant: a local Ollama URL and model. Advises only; cannot change settings.",
    'Notifications' => "when Unraid notifications are sent: wake only, both directions, or off.",
    'Debug' => "logging destination for the daemon's debug output.",
  ];
}

/* Operational facts that are hard to work out from the symptoms alone;
 * each is one sentence because the target is a small model. */
function swm_knowledge_pitfalls() {
  return [
    "A network limit below the measured floor can never be met - the countdown will never finish, however long you wait.",
    "BIOS ErP/EuP power saving cuts standby power to both the NIC and the clock, silently breaking wake-on-LAN AND the RTC alarm; disabling it fixes both.",
    "Wake-on-LAN magic packets are broadcast on the local network only - they do not cross subnets, VLANs or VPNs without a relay.",
    "A kernel-refused sleep naming a program 'would not pause' usually means that program was blocked mid-operation on a user share (FUSE); it is a race and often succeeds on the next attempt.",
    "A ZFS pool in SUSPENDED state (device lost mid-use) hangs suspend AND graceful shutdown; the Storage pools check vetoes sleep while one exists. Export pools before hot-unplugging their drive.",
    "An SMB share merely mounted by a Mac or Windows machine does not block sleep; only files actually open for use do.",
    "VMs with passed-through hardware (GPU, USB card) rarely survive host suspend, which is why their policy defaults to block.",
    "After waking, some containers (databases, VPN clients) hold dead connections - list them under 'Restart these containers after waking'.",
    "A shutdown window that follows a sleep window wakes the server one idle-time early by RTC alarm so it can shut down on time; that wake skips the hold-off and appears in the log as 'wake (to shut down)'. Nothing wakes a server whose mains a smart plug has cut.",
    "Two sleep windows covering the same minute with different actions open nothing: the server stays awake there and the Settings page refuses to save the overlap.",
  ];
}

/* The rendered knowledge block. $macs = [nic => MAC] with real addresses, or
 * [] for the masked export, which gets the placeholder and a pointer. */
function swm_knowledge_text($macs = []) {
  $t = "## Plugin knowledge\n\n### Waking this server\n\n";
  $t .= "- Wake-on-LAN: send a magic packet to the server's MAC, broadcast, port 9. Works from sleep; from full shutdown only if the BIOS keeps the NIC powered.\n";
  if ($macs) {
    foreach ($macs as $nic => $mac) $t .= "- This server's MAC ($nic): $mac\n";
    $mac = reset($macs);
  } else {
    $t .= "- This server's MAC addresses are shown on the plugin's Guide tab (masked out of this document).\n";
    $mac = '__MAC__';
  }
  foreach (swm_wake_commands() as $os => $cmd) {
    $t .= "- $os: ".str_replace('__MAC__', $mac, $cmd)."\n";
  }
  $t .= "- The RTC alarm (wake times, safety net, task wakes) needs no network and is programmed automatically at sleep.\n";

  $t .= "\n### What each setting does\n\n";
  foreach (swm_knowledge_settings() as $label => $what) $t .= "- **$label**: $what\n";

  $t .= "\n### Pitfalls worth knowing\n\n";
  foreach (swm_knowledge_pitfalls() as $p) $t .= "- $p\n";
  return $t;
}
