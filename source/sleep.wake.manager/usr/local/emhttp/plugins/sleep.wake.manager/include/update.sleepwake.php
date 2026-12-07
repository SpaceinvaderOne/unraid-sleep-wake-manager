<?PHP
/* Runs inside /update.php BEFORE the cfg file is written: normalize $_POST only.
 * The service restart happens via #command AFTER the write. */

foreach (['sleepDays','wakeTimes','vmPolicies','wolRelaySleep','wolRelayWake',
          'processList','pingHosts','extraDisks','arrayExclude','checkPoolList',
          'restartContainers','wakeForTasks'] as $k) {
  if (isset($_POST[$k])) $_POST[$k] = str_replace('"', '', preg_replace('/\s*,\s*/', ',', trim($_POST[$k])));
}
// container names are comma-separated too, so a literal "=" is never
// meaningful here - strip it rather than let a hand-typed entry look like
// the MAC=name pairing used elsewhere in this file
if (isset($_POST['restartContainers'])) $_POST['restartContainers'] = str_replace('=', '', $_POST['restartContainers']);

/* Sleep windows carry optional slash-separated options after the time range:
 * sleep|shutdown (this window's action), idle<N> (its idle minutes, 1-1440),
 * nowake (do not wake a sleeping server so this shutdown window can act).
 * Same grammar as swm_window_parse in the daemon and parseWindows in
 * schedule-strip.js. Reject the entire save if any window is invalid: an
 * empty schedule intentionally allows every hour of the permitted days.
 * Unraid's update.php honours $save; #command must also be removed so a
 * rejected save cannot restart the service. Default restores trusted defaults. */
if (isset($_POST['sleepWindows']) && !isset($_POST['#default'])) {
  $_POST['sleepWindows'] = preg_replace('/\s*,\s*/', ',', trim($_POST['sleepWindows']));
  $keep = [];
  $valid = true;
  foreach ($_POST['sleepWindows'] === '' ? [] : explode(',', $_POST['sleepWindows']) as $w) {
    if (!preg_match('/^((?:[01]?\d|2[0-3]):[0-5]\d-(?:[01]?\d|2[0-3]):[0-5]\d)((?:\/[a-z0-9]+)*)(@[0-6](?:\.[0-6])*)?$/', $w, $m)) { $valid = false; break; }
    $seen = []; $ok = true;
    foreach ($m[2] === '' ? [] : explode('/', substr($m[2], 1)) as $o) {
      if ($o === 'sleep' || $o === 'shutdown') { $k = 'action'; }
      elseif ($o === 'nowake') { $k = 'nowake'; }
      elseif (preg_match('/^idle(\d+)$/', $o, $im) && (int)$im[1] >= 1 && (int)$im[1] <= 1440) { $k = 'idle'; $o = 'idle'.(int)$im[1]; }
      else { $ok = false; break; }
      if (isset($seen[$k])) { $ok = false; break; }
      $seen[$k] = $o;
    }
    if (!$ok) { $valid = false; break; }
    $keep[] = $m[1].(isset($seen['action']) ? '/'.$seen['action'] : '')
                   .(isset($seen['idle']) ? '/'.$seen['idle'] : '')
                   .(isset($seen['nowake']) ? '/nowake' : '')
                   .($m[3] ?? '');
  }
  if (!$valid) {
    $save = false;
    unset($_POST['#command']);
    $message = 'Settings not saved. Correct the invalid sleep window, then apply your settings again.';
    if (function_exists('write_log')) write_log($message);
    return;
  }
  $_POST['sleepWindows'] = implode(',', $keep);
}

/* Values chosen from a <select> or written by the page's own JavaScript still
 * arrive as ordinary POST fields, so nothing stops a hand-made request putting
 * a quote or a newline in one. A quote would break out of the value when the
 * page renders it back; a newline would inject a second line into the cfg. */
foreach (['netInterface','wolOptions','service','checkArray','vmMode','gpuFix','gpuFailMode',
          'preFailMode','monitorMode','debug','notify','powerCurrency','powerCurrencySymbol',
          'preUserScripts','postUserScripts','ollamaUrl','ollamaModel'] as $k) {
  if (isset($_POST[$k])) $_POST[$k] = trim(str_replace(['"', "'", "\n", "\r"], '', $_POST[$k]));
}
// VM/pool names are free text from virsh/disks.ini and can legally contain
// "," or "=" - either one corrupts the name=policy / name-list csv formats
// below, so strip both from the name half of every entry before it is ever
// written to the cfg. A comma inside a name has already split it into extra
// tokens by the time it reaches $_POST (joined client-side); an orphaned
// token with no "=" carries no policy and is dropped rather than guessed at.
if (isset($_POST['vmPolicies'])) {
  $pairs = [];
  foreach (array_filter(explode(',', $_POST['vmPolicies'])) as $e) {
    $pos = strrpos($e, '=');
    if ($pos === false) continue;
    $name = str_replace([',', '='], '', substr($e, 0, $pos));
    if ($name === '') continue;
    $pairs[] = $name.'='.substr($e, $pos + 1);
  }
  $_POST['vmPolicies'] = implode(',', $pairs);
}
if (isset($_POST['checkPoolList']) && $_POST['checkPoolList'] !== 'all') {
  $names = [];
  foreach (array_filter(explode(',', $_POST['checkPoolList'])) as $n) {
    $n = str_replace([',', '='], '', $n);
    if ($n !== '') $names[] = $n;
  }
  $_POST['checkPoolList'] = implode(',', $names);
}
/* Array slots are named by Unraid itself - disk1..diskN, parity, parity2 - and
 * nothing else is ever a valid exclusion. A whitelist rather than a scrub, on
 * purpose: this list decides which disks may be busy while the server suspends,
 * so an entry that isn't a recognised slot should be dropped outright, never
 * cleaned up into something that might go on to match one. */
if (isset($_POST['arrayExclude'])) {
  $slots = [];
  foreach (array_filter(explode(',', $_POST['arrayExclude'])) as $s) {
    if (preg_match('/^(disk[0-9]+|parity[0-9]*)$/', $s)) $slots[] = $s;
  }
  $_POST['arrayExclude'] = implode(',', array_unique($slots));
}
foreach (['idleMinutes'=>30,'minSleep'=>15,'preTimeout'=>120,'holdoff'=>10,'maxSleepHours'=>0, 'userScriptWarnMinutes'=>30, 'userScriptCeiling'=>0,'wakeLeadMinutes'=>10] as $k => $dflt) {
  if (isset($_POST[$k]) && !preg_match('/^\d+$/', $_POST[$k])) $_POST[$k] = (string)$dflt;
}
if (isset($_POST['idleMinutes']) && (int)$_POST['idleMinutes'] < 1) $_POST['idleMinutes'] = '30';
if (isset($_POST['preTimeout']) && (int)$_POST['preTimeout'] < 5) $_POST['preTimeout'] = '120';
if (isset($_POST['netThresholdKB']) && $_POST['netThresholdKB'] !== '' && !preg_match('/^\d+$/', $_POST['netThresholdKB'])) $_POST['netThresholdKB'] = '';
// power figures: plain numbers (watts may be decimal, rate usually is)
foreach (['powerIdleW','powerSleepW','powerRate'] as $k) {
  if (!isset($_POST[$k])) continue;
  $v = str_replace([',', ' '], ['.', ''], trim($_POST[$k]));
  $_POST[$k] = preg_match('/^\d*\.?\d+$/', $v) ? $v : '';
}
if (isset($_POST['powerSleepW']) && $_POST['powerSleepW'] === '') $_POST['powerSleepW'] = '5';
if (isset($_POST['powerCurrencySymbol'])) $_POST['powerCurrencySymbol'] = str_replace(['"', "\r"], '', trim($_POST['powerCurrencySymbol']));

foreach (['checkSSH','checkTTY','checkSMB','checkMover','autoneg','dhcpRenew',
          'plexEnable','embyEnable','jellyfinEnable','healthCheck'] as $k) {
  $_POST[$k] = ($_POST[$k] ?? '') === 'yes' ? 'yes' : 'no';
}
// media URLs/tokens: strip quotes so they can't break the key="value" cfg write
foreach (['plexUrl','plexToken','embyUrl','embyKey','jellyfinUrl','jellyfinKey'] as $k) {
  if (isset($_POST[$k])) $_POST[$k] = str_replace(['"', "\r"], '', trim($_POST[$k]));
}
/* Monitor runs for a bounded period, so it cannot be left on and forgotten.
 * The end time is absolute and written here because this is the only place
 * with a clock at the moment the choice is made. Re-applying restarts it,
 * deliberately: if you changed a setting, the previous period was watching a
 * different configuration. */
if (($_POST['service'] ?? '') === '3') {
  $swmDays = (int)($_POST['monitorDays'] ?? 2);
  if ($swmDays < 1) $swmDays = 1;
  if ($swmDays > 7) $swmDays = 7;
  $_POST['monitorDays']  = (string)$swmDays;
  $_POST['monitorUntil'] = (string)(time() + $swmDays * 86400);
} else {
  $_POST['monitorUntil'] = '0';
}

foreach (['preScript','postScript'] as $k) {
  $_POST[$k] = urlencode(str_replace("\r", '', $_POST[$k] ?? ''));
}
?>
