<?PHP
/* Shared helpers for Sleep & Wake Manager. GPL-2.0. */

/* Currencies offered in the UI, in the order they are listed.
 * Keyed by ISO code so the two dollar-symbol currencies stay distinguishable. */
function swm_currencies() {
  return [
    'USD' => ['$',  'US dollar'],
    'GBP' => ['£',  'Pound sterling'],
    'EUR' => ['€',  'Euro'],
    'JPY' => ['¥',  'Japanese yen'],
    'CNY' => ['¥',  'Chinese yuan'],
    'AUD' => ['$',  'Australian dollar'],
    'CAD' => ['$',  'Canadian dollar'],
    'NZD' => ['$',  'New Zealand dollar'],
    'CHF' => ['CHF','Swiss franc'],
    'INR' => ['₹',  'Indian rupee'],
    'KRW' => ['₩',  'South Korean won'],
    'BRL' => ['R$', 'Brazilian real'],
    'MXN' => ['$',  'Mexican peso'],
    'ZAR' => ['R',  'South African rand'],
    'SEK' => ['kr', 'Swedish krona'],
    'NOK' => ['kr', 'Norwegian krone'],
    'DKK' => ['kr', 'Danish krone'],
    'PLN' => ['zł', 'Polish zloty'],
    'CZK' => ['Kč', 'Czech koruna'],
    'custom' => ['',  'Other (enter symbol)'],
  ];
}

/* Best guess at the user's currency from the server's timezone, so the field
 * starts sensible instead of assuming everyone is in one country. */
function swm_detect_currency() {
  $tz = @readlink('/etc/localtime');
  $tz = $tz ? preg_replace('#^.*/zoneinfo/#', '', $tz) : (date_default_timezone_get() ?: '');
  $exact = [
    'Europe/London'=>'GBP', 'Europe/Dublin'=>'EUR', 'Europe/Zurich'=>'CHF',
    'Europe/Stockholm'=>'SEK', 'Europe/Oslo'=>'NOK', 'Europe/Copenhagen'=>'DKK',
    'Europe/Warsaw'=>'PLN', 'Europe/Prague'=>'CZK', 'Europe/Moscow'=>'EUR',
    'Asia/Tokyo'=>'JPY', 'Asia/Shanghai'=>'CNY', 'Asia/Hong_Kong'=>'CNY',
    'Asia/Kolkata'=>'INR', 'Asia/Calcutta'=>'INR', 'Asia/Seoul'=>'KRW',
    'Africa/Johannesburg'=>'ZAR', 'America/Sao_Paulo'=>'BRL',
    'America/Mexico_City'=>'MXN',
  ];
  if (isset($exact[$tz])) return $exact[$tz];
  [$region] = array_pad(explode('/', $tz, 2), 2, '');
  switch ($region) {
    case 'Europe':    return 'EUR';   // most of the zone is the eurozone
    case 'Australia': return 'AUD';
    case 'Pacific':   return $tz === 'Pacific/Auckland' ? 'NZD' : 'USD';
    case 'America':   return preg_match('#^America/(Toronto|Vancouver|Edmonton|Winnipeg|Halifax|St_Johns|Regina|Montreal)#', $tz) ? 'CAD' : 'USD';
    default:          return 'USD';
  }
}

/* The symbol to print, honouring an explicit choice then a custom string. */
function swm_currency_symbol($cfg) {
  $list = swm_currencies();
  $code = $cfg['powerCurrency'] ?? '';
  if ($code === '') $code = swm_detect_currency();
  if ($code === 'custom') return (string)($cfg['powerCurrencySymbol'] ?? '');
  return $list[$code][0] ?? '$';
}

/* MAC addresses of the physical NICs, for the "how to wake this server" panel.
 * Unraid's own br0 (and any br0.<vlan>) has no name that the prefix list below
 * catches, but - like every other software-only device - it has no "device"
 * symlink (nothing real behind it in sysfs), which is what actually excludes
 * it here. br0 and its VLAN devices (br0.10, say) carry eth0's MAC, so
 * without that test the same address would be listed several times over. */
function swm_macs() {
  $out = [];
  foreach (glob('/sys/class/net/*') ?: [] as $p) {
    $n = basename($p);
    if (preg_match('/^(lo|docker|veth|virbr|vnet|br-|shim|tunl|wg|tailscale|bond)/', $n)) continue;
    if (!file_exists("$p/device")) continue;
    $mac = trim((string)@file_get_contents("$p/address"));
    if ($mac && $mac !== '00:00:00:00:00:00') $out[$n] = strtoupper($mac);
  }
  return $out;
}

/* Energy and money saved so far, from the measured sleep total. Money is
 * derived from kWh at the CURRENT rate rather than accumulated, so changing
 * tariff never rewrites history. */
function swm_savings($cfg, $file = '/boot/config/plugins/sleep.wake.manager/savings.cfg') {
  $sav   = @parse_ini_file($file) ?: [];
  $slept = (int)($sav['sleptSeconds'] ?? 0);
  $since = (int)($sav['since'] ?? 0);
  $idle  = (float)($cfg['powerIdleW'] ?? 0);
  $sleepW= (float)($cfg['powerSleepW'] ?? 0);
  $rate  = (float)($cfg['powerRate'] ?? 0);
  $delta = $idle - $sleepW;
  $kwh   = ($delta > 0) ? ($delta / 1000) * ($slept / 3600) : 0.0;
  return [
    'slept'    => $slept,
    'since'    => $since,
    'kwh'      => round($kwh, 2),
    'cost'     => ($rate > 0) ? round($kwh * $rate, 2) : null,
    'symbol'   => swm_currency_symbol($cfg),
    'haveRate' => $rate > 0,
    'havePower'=> $delta > 0,
  ];
}

/* Windows as words, for the summary and the export:
 * "06:00-23:00 (sleep, 15 min), 23:00-06:00 (shut down, 10 min, Sun Sat)".
 * Mirrors the option grammar of swm_window_parse; an option it does not
 * know is simply not described, since the daemon skips that window anyway. */
function swm_windows_describe($csv, $cfg) {
  $csv = trim((string)$csv);
  if ($csv === '') return 'any time';
  $dflt = ((string)($cfg['service'] ?? '1') === '2') ? 'shut down' : 'sleep';
  $gidle = (string)($cfg['idleMinutes'] ?? '30');
  $days = ['0'=>'Sun','1'=>'Mon','2'=>'Tue','3'=>'Wed','4'=>'Thu','5'=>'Fri','6'=>'Sat'];
  $out = [];
  foreach (array_filter(explode(',', $csv)) as $w) {
    $dl = '';
    if (($at = strpos($w, '@')) !== false) { $dl = substr($w, $at + 1); $w = substr($w, 0, $at); }
    $parts = explode('/', $w); $range = array_shift($parts);
    $act = $dflt; $idle = $gidle; $nowake = false;
    foreach ($parts as $o) {
      if ($o === 'sleep') $act = 'sleep';
      elseif ($o === 'shutdown') $act = 'shut down';
      elseif ($o === 'nowake') $nowake = true;
      elseif (preg_match('/^idle(\d+)$/', $o, $m)) $idle = (string)(int)$m[1];
    }
    $bits = [$act, $idle.' min'];
    if ($act === 'shut down' && $nowake) $bits[] = 'no wake for it';
    if ($dl !== '') { $n = []; foreach (explode('.', $dl) as $d) $n[] = $days[$d] ?? $d; $bits[] = implode(' ', $n); }
    $out[] = $range.' ('.implode(', ', $bits).')';
  }
  return implode(', ', $out);
}
