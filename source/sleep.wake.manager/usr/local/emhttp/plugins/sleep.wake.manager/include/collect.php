<?PHP
/* One collector for everything that reads the live system on behalf of an AI
 * destination. The export endpoint (masked, bound for a frontier model) and
 * the Ollama assistant (unmasked, local) both consume this - built once so
 * the two can never be describing different servers.
 *
 * Read-only throughout. Rendering lives in export.php; this file only
 * gathers, which is what lets the renderer's tests run on a machine with no
 * docker, no virsh and no smbstatus. */
require_once __DIR__ . '/export.php';
require_once __DIR__ . '/swm-common.php';

/* Every exec is wrapped in timeout: a wedged docker daemon must cost this
 * page eight seconds, not a PHP worker. `timeout` is coreutils and always
 * present on Unraid - the daemon avoids it only for the sake of the macOS
 * machine the test suite runs on, and this file never runs there. */
function swm_collect_exec($cmd) {
  exec("timeout 8 $cmd 2>/dev/null", $o);
  return $o;
}

/* The full data bundle for swm_export_build(). */
function swm_collect_bundle($days) {
  $docroot = $GLOBALS['docroot'] ?? ($_SERVER['DOCUMENT_ROOT'] ?: '/usr/local/emhttp');
  $swm = 'sleep.wake.manager';
  $plg = "$docroot/plugins/$swm";
  $bin = "$plg/scripts/sleepwake";
  $run = "/var/run/$swm";
  $cfg = parse_plugin_cfg($swm);
  $defaults = @parse_ini_file("$plg/default.cfg") ?: [];

  if ($days < 1) $days = 1;
  if ($days > 7) $days = 7;

  /* --- the period --------------------------------------------------------- */
  $to = time();
  $from = $to - $days * 86400;
  $samples = swm_report_samples(["/boot/config/plugins/$swm/history/trace.log", "$run/trace"], $from, $to);
  $report = swm_report_build($samples, $cfg, $from, $to);

  /* Day rows, from the same function as the Report tab, so the export and the
   * page cannot describe the same day differently. */
  $dayRows = [];
  foreach (swm_report_days($report, $from, $to) as $day) {
    $m = $day['minutes'];
    $dayRows[] = [$day['label'], $m['slept'] + $m['off'], $m['held'], $m['nodata'], trim($day['head'].'. '.$day['text'], '. ')];
  }

  /* --- live state --------------------------------------------------------- */
  $status = json_decode((string)@file_get_contents("$run/status.json"), true);
  $checks = json_decode(implode('', swm_collect_exec(escapeshellarg($bin).' check')), true)['checks'] ?? [];
  $ready  = json_decode(implode('', swm_collect_exec(escapeshellarg($bin).' ready')), true)['checks'] ?? [];
  $attr   = @file("$run/attr.rate", FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES) ?: [];
  $history = @file("$run/history.log", FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES) ?: [];

  $monitorWould = 0;
  foreach (@file("$run/monitor.would", FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES) ?: [] as $line) {
    $t = (int)trim($line);
    if ($t >= $from && $t <= $to) $monitorWould++;
  }

  /* --- names the masker should know about ----------------------------------
   * Candidates, not registrations: only the ones the document actually
   * mentions are promoted to pseudonyms, so the legend stays exactly as long
   * as it needs to be. The unmasked (Ollama) path simply never uses them. */
  $names = [];
  $names['container'] = swm_collect_exec('docker ps --format {{.Names}}');
  $names['vm'] = array_filter(swm_collect_exec('virsh list --name'));

  $names['pool'] = [];
  foreach (swm_collect_exec('zpool list -H -o name') as $p) {
    // Unraid's array slots surface as single-device pools named diskN; those
    // names are generic and the masker's disk rule keeps them anyway.
    if (!preg_match('/^(disk[0-9]+|parity[0-9]*)$/', trim($p))) $names['pool'][] = trim($p);
  }

  $names['share'] = [];
  foreach (@scandir('/mnt/user') ?: [] as $e) {
    if ($e[0] !== '.' && is_dir("/mnt/user/$e")) $names['share'][] = $e;
  }

  /* Unraid's own users; system accounts are noise and "root" is generic */
  $names['user'] = [];
  foreach (@file('/etc/passwd', FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES) ?: [] as $pw) {
    $f = explode(':', $pw);
    if (count($f) >= 3 && (int)$f[2] >= 1000 && $f[0] !== 'nobody') $names['user'][] = $f[0];
  }

  /* client machines the neighbour panel has already resolved */
  $names['host'] = [];
  foreach (@file("$run/names.cache", FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES) ?: [] as $nc) {
    $f = explode("\t", $nc);
    if (isset($f[1]) && $f[1] !== '') $names['host'][] = $f[1];
  }
  /* Whoever asked for a sleep, from the request records - the SSH client ip and
   * any friendly label. Learned as host candidates so "requested by 192.0.2.5
   * (example-laptop)" in the activity log masks to host-N in the frontier export,
   * while the local assistant sees it as-is. */
  foreach (glob("$run/requests/*.req") ?: [] as $rf) {
    foreach (@file($rf, FILE_IGNORE_NEW_LINES) ?: [] as $ln) {
      if (strncmp($ln, 'source=', 7) !== 0) continue;
      $src = substr($ln, 7);
      if ($src === '') continue;
      // "ip (label)" -> learn the ip and the label separately
      if (preg_match('/^(\S+) \((.+)\)$/', $src, $m)) { $names['host'][] = $m[1]; $names['host'][] = $m[2]; }
      else $names['host'][] = $src;
    }
  }

  /* basenames of files currently open over SMB, via the daemon's own parser
   * so the two can never disagree about what smbstatus says */
  $names['file'] = [];
  $cmd = 'SWM_LIB=1 source '.escapeshellarg($bin).'; smbstatus -L --json 2>/dev/null | swm_smb_open_paths';
  foreach (swm_collect_exec('bash -c '.escapeshellarg($cmd)) as $path) {
    $p = explode("\t", trim($path))[0];
    $b = basename($p);
    if ($b !== '' && $b !== '.') $names['file'][] = $b;
  }

  /* Include every display adapter, not just NVIDIA, so diagnostics also
   * identify integrated graphics and adapters from other vendors. */
  $gpus = [];
  foreach (swm_collect_exec('lspci') as $l) {
    if (preg_match('/(VGA compatible controller|3D controller|Display controller): (.+)$/', $l, $m)) $gpus[] = $m[2];
  }

  return [
    'version'  => trim((string)@file_get_contents("$plg/VERSION")),
    'savings'  => swm_savings($cfg),
    'gpus'     => $gpus,
    'macs'     => swm_macs(),
    'unraid'   => trim((string)(@parse_ini_file('/etc/unraid-version')['version'] ?? 'unknown')),
    'kernel'   => trim((string)@file_get_contents('/proc/sys/kernel/osrelease')),
    'memSleep' => trim((string)@file_get_contents('/sys/power/mem_sleep')),
    'cfg' => $cfg, 'defaults' => $defaults,
    'status' => $status, 'checks' => $checks, 'ready' => $ready,
    'report' => $report, 'periodDays' => $days, 'from' => $from, 'to' => $to,
    'dayRows' => $dayRows, 'attr' => $attr,
    'history' => $history, 'monitorWould' => $monitorWould,
    'names' => $names,
  ];
}
