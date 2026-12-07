<?PHP
$docroot = $docroot ?? $_SERVER['DOCUMENT_ROOT'] ?: '/usr/local/emhttp';
require_once "$docroot/webGui/include/Wrappers.php";
require_once __DIR__ . '/swm-common.php';
header('Content-Type: application/json');

$run  = '/var/run/sleep.wake.manager';
$plg  = "$docroot/plugins/sleep.wake.manager";
$bin  = "$plg/scripts/sleepwake";
$cfg  = parse_plugin_cfg('sleep.wake.manager');
$out  = ['running'=>false,'csrf'=>(string)(@parse_ini_file('/var/local/emhttp/var.ini')['csrf_token'] ?? ''),
         'status'=>null,'history'=>[],'netBytes'=>null,
         'netInterface'=>($cfg['netInterface'] ?? '') ?: 'eth0','now'=>time(),
         'netLimit'=>$cfg['netThresholdKB'] ?? '','idleMinutes'=>$cfg['idleMinutes'] ?? '30',
         // enabled but not running is a real state with no way out of it from
         // this page: it is where the legacy changeover leaves you, because
         // nothing fires when the old plugin is removed.
         //
         // Monitor counts as enabled. It runs the daemon and every check, so
         // "set to run but not running" applies to it exactly as to the other
         // two modes.
         'enabled'=>in_array((string)($cfg['service'] ?? '0'), ['1','2','3'], true),
         // ...which is why the mode is stated outright rather than left to be
         // inferred from a boolean that cannot express four states.
         'mode'=>(['0'=>'off','1'=>'sleep','2'=>'shutdown','3'=>'monitor'][(string)($cfg['service'] ?? '0')] ?? 'off'),
         'legacy'=>is_dir('/usr/local/emhttp/plugins/dynamix.s3.sleep'),'procTest'=>null,
         'savings'=>swm_savings($cfg)];

$inh = $run.'/inhibit';
$out['inhibit'] = ['active'=>false,'until'=>0];
if (is_file($inh)) {
  $exp = (int)trim((string)@file_get_contents($inh));
  // an expired timed inhibit no longer counts; the daemon clears the file itself
  if ($exp === 0 || $exp > time()) $out['inhibit'] = ['active'=>true,'until'=>$exp];
}

$lock = '/var/lock/sleepwake.lck';
if (is_file($lock)) {
  $pid = trim((string)@file_get_contents($lock));
  $out['running'] = $pid !== '' && is_dir("/proc/$pid");
}
$raw = @file_get_contents("$run/status.json");
if ($raw !== false) $out['status'] = json_decode($raw, true);

foreach (@file("$run/history.log", FILE_IGNORE_NEW_LINES|FILE_SKIP_EMPTY_LINES) ?: [] as $line) {
  $out['history'][] = explode(' ', $line, 2);
}

$iface = $out['netInterface'];
foreach (@file('/proc/net/dev') ?: [] as $line) {
  $f = preg_split('/\s+/', trim($line));
  if (($f[0] ?? '') === "$iface:") { $out['netBytes'] = (int)$f[1] + (int)$f[9]; break; }
}

$swmPost = ($_SERVER['REQUEST_METHOD'] ?? 'GET') === 'POST';

// The scan, process listing and pattern test are POST-only: Unraid enforces
// CSRF on POST, so they cannot be triggered by a cross-site GET.
if ($swmPost && !empty($_POST['neigh'])) {
  if ($_POST['neigh'] === 'scan') {
    // Active sweep: ping the host's /24 in parallel (~2s) so devices the
    // server has not talked to recently appear in the neighbour table.
    exec("ip -4 addr show scope global 2>/dev/null | awk '/inet /{print \$2; exit}'", $ao);
    if (preg_match('/^(\d+\.\d+\.\d+)\.\d+/', $ao[0] ?? '', $mm)) {
      exec('bash -c ' . escapeshellarg('for i in $(seq 1 254); do ping -c1 -W1 ' . $mm[1] . '.$i >/dev/null 2>&1 & done; wait'));
    }
  }
  /* The daemon owns this: it filters out neighbours learned on docker, libvirt
   * and VPN interfaces, and optionally resolves names. Asking for names is a
   * separate, slower request so the list can be shown immediately. */
  $arg = empty($_POST['names']) ? '' : ' names';
  exec("$bin neighbours$arg 2>/dev/null", $no);
  $nj = json_decode(implode('', $no), true);
  $out['neighbors'] = is_array($nj) && isset($nj['neighbours']) ? $nj['neighbours'] : [];
}

if ($swmPost && !empty($_POST['proclist'])) {
  // Deduplicated list of real application processes for the picker. Kernel
  // threads (children of kthreadd, PID 2) are dropped by parentage - the
  // reliable way, since their names aren't bracketed in comm. A light
  // denylist then removes always-on infra/system daemons that are only noise.
  // Container processes appear here too (host PID namespace), so Docker
  // encodes (HandBrakeCLI, ffmpeg, ...) show up when they are actually running.
  $noise = '/^(s6-|runsv|dumb-init|tini|dockerd|docker-proxy|containerd|shfs|emhttp|nginx|php-fpm|rsyslog|crond|atd|ntpd|dbus|dbus-daemon|avahi-daemon|agetty|login|sshd|sshd-session|su|sudo|bash|sh|dash|ps|awk|gawk|sed|grep|pgrep|sleep|monitor_|monitor$|wsdd2|nmbd|smbd|winbindd|rpcbind|rpc\.|udevd|systemd|elogind|polkitd|dhcpcd|dnsmasq|tailscaled?|wireguard|unraid-api|cgroup2-|inotifywait|start-|cron\.sh)/';
  $tally = [];
  exec('ps -eo pid=,ppid=,comm= 2>/dev/null', $ps);
  foreach ($ps as $line) {
    if (!preg_match('/^\s*(\d+)\s+(\d+)\s+(.+?)\s*$/', $line, $m)) continue;
    if ($m[1] === '2' || $m[2] === '2') continue;   // kthreadd and kernel threads
    $c = $m[3];
    if ($c === '' || preg_match($noise, $c)) continue;
    $tally[$c] = ($tally[$c] ?? 0) + 1;
  }
  ksort($tally, SORT_NATURAL | SORT_FLAG_CASE);
  $out['procList'] = [];
  foreach ($tally as $name => $count) $out['procList'][] = ['name' => $name, 'count' => $count];
}

if ($swmPost && !empty($_POST['containers'])) {
  exec('docker ps --format "{{.Names}}" 2>/dev/null', $cn);
  sort($cn, SORT_NATURAL | SORT_FLAG_CASE);
  $out['containers'] = $cn;
}

if ($swmPost && !empty($_POST['userscripts'])) {
  // No CLI verb lists User Scripts. The folder/name rules - AppleDouble
  // litter, CRLF names, the folder-name fallback - already live in the
  // daemon, so source it in library mode rather than reimplementing them
  // here a second time and letting the two drift apart.
  $cmd = 'SWM_LIB=1 source '.escapeshellarg($bin).'; swm_us_installed && echo 1 || echo 0; swm_us_list';
  exec('bash -c '.escapeshellarg($cmd).' 2>/dev/null', $usOut);
  $out['installed'] = ($usOut[0] ?? '0') === '1';
  $out['scripts'] = [];
  foreach (array_slice($usOut, 1) as $usLine) {
    // tab-separated folder/name; a name may legitimately contain almost
    // anything (user-controlled), so split on the first tab only
    $parts = explode("\t", $usLine, 2);
    if (count($parts) === 2) $out['scripts'][] = ['folder' => $parts[0], 'name' => $parts[1]];
  }
}

if ($swmPost && !empty($_POST['tasks'])) {
  // Unraid's own schedules, so the settings page can offer "wake in time
  // for...". monitor.cron runs every minute - waking early for it is
  // meaningless, so it is left out. parity.cron only exists while a parity
  // check is actually scheduled.
  $out['tasks'] = [];
  foreach (glob('/boot/config/plugins/dynamix/*.cron') ?: [] as $path) {
    $name = basename($path, '.cron');
    if ($name === 'monitor') continue;
    exec($bin.' cron-next '.escapeshellarg($path).' 2>/dev/null', $tn);
    $next = trim($tn[0] ?? '');
    unset($tn);
    $out['tasks'][] = [
      'path'  => $path,
      'label' => ucfirst(str_replace('-', ' ', $name)),
      'next'  => ctype_digit($next) ? (int)$next : null,
    ];
  }
}

if ($swmPost && !empty($_POST['patterns'])) {
  $out['procTest'] = [];
  foreach (explode(',', $_POST['patterns']) as $p) {
    $p = trim($p);
    if ($p === '') continue;
    exec('pgrep -c -f '.escapeshellarg($p).' 2>/dev/null', $n);
    $out['procTest'][$p] = (int)($n[0] ?? 0);
    unset($n);
  }
}
/* Counting only the minutes when sleep was actually permitted - the schedule
 * and a manual inhibit are the user saying "not yet", not reasons the server
 * stayed awake. One cycle is one minute, so every counter is already in
 * minutes. "window" is how long this measurement has really been running,
 * because the file restarts on a settings change: claiming "the last 24 hours"
 * an hour after someone edited a setting is simply untrue. */
$bl = ['eligible'=>0, 'sleeps'=>0, 'slept'=>0, 'best'=>0, 'resets'=>0,
       'window'=>0, 'top'=>[], 'restarts'=>[]];
$blRaw = @file_get_contents($run.'/blockers.csv');
if ($blRaw) {
  $direct = ['eligible'=>1, 'sleeps'=>1, 'slept'=>1, 'best'=>1, 'resets'=>1];
  foreach (preg_split('/\s+/', trim($blRaw)) as $pair) {
    [$k, $v] = array_pad(explode('=', $pair, 2), 2, '');
    if ($k === '') continue;
    if ($k === 'start') { $bl['window'] = max(0, time() - (int)$v); continue; }
    if ($k === 'cfg') continue;
    if (isset($direct[$k])) { $bl[$k] = (int)$v; continue; }
    // r_<check> is how many times that check restarted the countdown, which is
    // the number that actually explains a server that never sleeps. The bare
    // <check> counters are blocked minutes, shown for checks with no restarts.
    if (strncmp($k, 'r_', 2) === 0) { $bl['restarts'][substr($k, 2)] = (int)$v; continue; }
    if ((int)$v > 0) $bl['top'][] = ['name'=>$k, 'minutes'=>(int)$v];
  }
  usort($bl['top'], function($a, $b) { return $b['minutes'] - $a['minutes']; });
  $bl['top'] = array_slice($bl['top'], 0, 3);
  arsort($bl['restarts']);
}
$out['blockers'] = $bl;

/* Why the countdown jumped back, for the line under the timer. Without it the
 * timer reads as a slot machine rather than a countdown. */
$lrRaw = trim((string)@file_get_contents($run.'/lastreset'));
if ($lrRaw !== '') {
  $p = array_pad(explode(' ', $lrRaw, 3), 3, '');
  $out['lastReset'] = ['when'=>(int)$p[0], 'name'=>$p[1], 'reason'=>$p[2]];
}

/* What this server's network actually does when it is quiet - THE floor,
 * from the same function the Report tab and the export use, over the last 24
 * hours of the RAM trace. Sharing the calculation keeps typical traffic and
 * threshold suggestions consistent across these views. */
require_once __DIR__ . '/report.php';
$swmNf = swm_report_floor(swm_report_samples([$run.'/trace'], time() - 86400, time()));
if ($swmNf && $swmNf['samples'] >= 5) $out['netFloor'] = $swmNf;

/* Which shares live on the disk that is keeping the server awake. A fact we can
 * state without guessing: the top-level directories of a disk are its shares.
 * We deliberately do NOT claim to know which process is responsible - on a FUSE
 * user share that cannot be established, and a confident wrong answer sends
 * somebody off to change the wrong thing. */
foreach (($out['status']['checks'] ?? []) as $swmChk) {
  if (($swmChk['name'] ?? '') !== 'disks' || ($swmChk['state'] ?? '') === 'ok') continue;
  $swmWhich = strtolower(str_replace(' ', '', preg_replace('/\s+is active$/', '', $swmChk['reason'] ?? '')));
  if ($swmWhich === '' || strpbrk($swmWhich, '/.') !== false) break;   // never a path
  foreach (glob('/mnt/*', GLOB_ONLYDIR) ?: [] as $swmMnt) {
    if (strtolower(basename($swmMnt)) !== $swmWhich) continue;
    $swmShares = [];
    foreach (scandir($swmMnt) ?: [] as $swmEnt) {
      if ($swmEnt[0] === '.' || !is_dir("$swmMnt/$swmEnt")) continue;
      $swmShares[] = $swmEnt;
    }
    sort($swmShares, SORT_NATURAL | SORT_FLAG_CASE);
    $out['diskShares'] = ['disk'=>basename($swmMnt), 'shares'=>$swmShares,
      'appdata'=>(bool)array_intersect(array_map('strtolower', $swmShares),
                                       ['appdata', 'system', 'domains'])];
    break;
  }
  break;
}

echo json_encode($out);
?>
