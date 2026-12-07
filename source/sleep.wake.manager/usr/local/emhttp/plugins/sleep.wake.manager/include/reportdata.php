<?PHP
/* The report, as JSON. All the arithmetic lives in report.php; this decides
 * which period to read, from which files, and hands back something a page can
 * draw without knowing anything about timezones. */
$docroot = $docroot ?? $_SERVER['DOCUMENT_ROOT'] ?: '/usr/local/emhttp';
require_once "$docroot/webGui/include/Wrappers.php";
require_once __DIR__ . '/report.php';
header('Content-Type: application/json');

$swm  = 'sleep.wake.manager';
$run  = "/var/run/$swm";
$cfg  = parse_plugin_cfg($swm);
$days = (int)($_GET['days'] ?? 1);
if ($days < 1) $days = 1;
if ($days > 7) $days = 7;

/* Both copies, flash first: the live buffer is newer, and later files win on a
 * duplicate minute. */
$files = ["/boot/config/plugins/$swm/history/trace.log", "$run/trace"];

$to = time();
$from = $to - $days * 86400;
$samples = swm_report_samples($files, $from, $to);
$r = swm_report_build($samples, $cfg, $from, $to);

/* Day rows are cut, sorted and summed up server-side. The browser may well be
 * in a different timezone to the server, and a report that puts last night's
 * sleep on the wrong row - or an hour out - is worse than no report. The page
 * draws these rows as they come; the minute-by-minute bands they were built
 * from stay here. */
$r['days'] = swm_report_days($r, $from, $to);
unset($r['bands']);
$r['tz'] = date('T');
$r['now'] = $to;
/* The polyline must break where the record does - across a sleep, a power-off,
 * a stopped daemon - rather than draw a connecting stroke through hours that
 * were never measured. The page needs to know what step size counts as
 * continuous, and that changes when the points are downsampled. */
$r['netStep'] = $days > 1 ? 300 : 60;
$r['idleMinutes'] = (int)($cfg['idleMinutes'] ?? 30);
$r['netLimit'] = ($cfg['netThresholdKB'] ?? '') === '' ? null : (int)$cfg['netThresholdKB'];

/* A week of per-minute points is more than any chart can show and more than the
 * browser should be asked to carry, so older periods come back as five-minute
 * peaks. Peaks rather than averages on purpose: a burst that crossed the limit
 * is the whole reason somebody is looking, and averaging is how you lose it. */
if ($days > 1) $r['net'] = swm_report_downsample($r['net'], 300);

/* Monitor mode's payoff. Without this it watches for two days and then has
 * nothing to show for it. */
$r['monitor'] = ['on' => (string)($cfg['service'] ?? '0') === '3',
                 'until' => (int)($cfg['monitorUntil'] ?? 0), 'would' => 0];
foreach (@file("$run/monitor.would", FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES) ?: [] as $line) {
  $t = (int)trim($line);
  if ($t >= $from && $t <= $to) $r['monitor']['would']++;
}

echo json_encode($r);
