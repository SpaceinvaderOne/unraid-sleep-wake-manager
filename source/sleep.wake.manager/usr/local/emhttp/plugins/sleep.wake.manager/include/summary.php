<?PHP
/* The settings, as a paragraph somebody can paste into a forum post.
 *
 * "What are your settings?" is the first question anybody asks on a support
 * thread, and the honest answer is forty controls across nine sections. This
 * renders the handful that matter: the core three, which are always relevant,
 * plus everything that differs from the shipped defaults - because a setting
 * left alone is not evidence, and listing it buries the ones that are.
 *
 * Every value goes through include/mask.php on the way out. That is the
 * feature rather than a polish pass: the destination is a public forum.
 */
require_once __DIR__ . '/mask.php';
require_once __DIR__ . '/swm-common.php';

/* One entry per ROW of the settings page, not per config key, because several
 * keys share a row and read far better together - "Stay awake while users are
 * connected: SSH, SMB" rather than three booleans nobody can reassemble.
 *
 * Labels are the exact on-screen strings. tests/test_summary_php.sh asserts
 * each one still appears in SleepWakeSettings.page, so a label edited on the
 * page and forgotten here fails the build rather than drifting quietly. */
function swm_summary_rows() {
  return [
    // section, label, keys, renderer
    ['Mode', 'Execute function', ['service'], function($c) {
      $m = ['0'=>'Disabled', '1'=>'Sleep', '2'=>'Shutdown', '3'=>'Monitor'];
      return $m[(string)($c['service'] ?? '0')] ?? 'Disabled';
    }],
    ['Schedule', 'Sleep allowed during', ['sleepWindows','sleepDays'], function($c) {
      $w = trim((string)($c['sleepWindows'] ?? ''));
      $d = trim((string)($c['sleepDays'] ?? ''));
      $days = ['0'=>'Sun','1'=>'Mon','2'=>'Tue','3'=>'Wed','4'=>'Thu','5'=>'Fri','6'=>'Sat'];
      // strlen, not the default truthiness test: PHP calls the string "0"
      // falsy, so a plain array_filter drops Sunday and reports six days.
      $dl = [];
      foreach (array_filter(explode(',', $d), 'strlen') as $n) $dl[] = $days[$n] ?? $n;
      $dtxt = (count($dl) === 7) ? 'every day' : (count($dl) ? implode(' ', $dl) : 'no days');
      return swm_windows_describe($w, $c).' · '.$dtxt;
    }],
    ['Schedule', 'Wake the server automatically', ['wakeTimes'], function($c) {
      $v = trim((string)($c['wakeTimes'] ?? ''));
      if ($v === '') return 'none';
      // A wake time's optional label is user text and can name anything
      $out = [];
      foreach (array_filter(explode(',', $v)) as $e) $out[] = strtok($e, '=');
      return implode(', ', $out);
    }],
    ['Schedule', 'Minimum useful sleep', ['minSleep'], function($c) { return $c['minSleep'].' min'; }],
    ['Schedule', 'Safety wake after', ['maxSleepHours'], function($c) {
      return ((int)$c['maxSleepHours'] === 0) ? 'off' : $c['maxSleepHours'].' hours';
    }],
    ['Schedule', 'Never sleep during', ['checkMover'], function($c) {
      return 'parity operations'.(($c['checkMover'] ?? '') === 'yes' ? ', mover' : '');
    }],
    ['Unraid\'s own jobs', 'Wake in time for', ['wakeForTasks','wakeLeadMinutes'], function($c) {
      $v = trim((string)($c['wakeForTasks'] ?? ''));
      if ($v === '') return 'nothing';
      $n = [];
      foreach (array_filter(explode(',', $v)) as $p) $n[] = basename($p, '.cron');
      return implode(', ', $n).' ('.$c['wakeLeadMinutes'].' min lead)';
    }],

    ['Idle conditions', 'Idle time before sleep', ['idleMinutes'], function($c) { return $c['idleMinutes'].' min'; }],
    ['Idle conditions', 'Wait for array disk inactivity', ['checkArray','arrayExclude'], function($c) {
      $a = (string)($c['checkArray'] ?? 'yes');
      if ($a === 'no') return 'no';
      if ($a !== 'some') return 'yes';
      return 'yes, except '.swm_mask_disks($c['arrayExclude'] ?? '');
    }],
    ['Idle conditions', 'Wait for pool inactivity', ['checkPoolList'], function($c) {
      $v = trim((string)($c['checkPoolList'] ?? ''));
      if ($v === '') return 'none';
      return ($v === 'all') ? 'all pools' : swm_mask_list('pool', $v);
    }],
    ['Idle conditions', 'Also monitor unassigned disks', ['extraDisks'], function($c) {
      $n = count(array_filter(array_map('trim', explode(',', (string)($c['extraDisks'] ?? '')))));
      return $n ? "$n disk".($n === 1 ? '' : 's') : 'none';
    }],
    ['Idle conditions', 'Network must be quieter than', ['netThresholdKB','netInterface'], function($c) {
      $t = trim((string)($c['netThresholdKB'] ?? ''));
      if ($t === '') return 'not checked';
      return $t.' KB/s on '.(($c['netInterface'] ?? '') ?: 'eth0');
    }],
    ['Idle conditions', 'Stay awake while users are connected', ['checkSSH','checkTTY','checkSMB'], function($c) {
      $on = [];
      if (($c['checkSSH'] ?? '') === 'yes') $on[] = 'SSH/telnet';
      if (($c['checkTTY'] ?? '') === 'yes') $on[] = 'local console';
      if (($c['checkSMB'] ?? '') === 'yes') $on[] = 'open SMB files';
      return $on ? implode(', ', $on) : 'none';
    }],
    ['Idle conditions', 'Stay awake while these hosts respond', ['pingHosts'], function($c) {
      return swm_mask_hosts($c['pingHosts'] ?? '');
    }],
    ['Idle conditions', 'Stay awake while these processes run', ['processList'], function($c) {
      $v = trim((string)($c['processList'] ?? ''));
      return $v === '' ? 'none' : swm_mask_list('process', $v);
    }],
    ['Idle conditions', 'Stay awake while media is streaming',
     ['plexEnable','plexUrl','plexToken','embyEnable','embyUrl','embyKey','jellyfinEnable','jellyfinUrl','jellyfinKey'],
     function($c) {
      $on = [];
      foreach ([['plex','plexEnable','plexUrl','plexToken'],
                ['Emby','embyEnable','embyUrl','embyKey'],
                ['Jellyfin','jellyfinEnable','jellyfinUrl','jellyfinKey']] as $m) {
        if (($c[$m[1]] ?? '') !== 'yes') continue;
        $on[] = ucfirst($m[0]).' at '.swm_mask_url($c[$m[2]] ?? '').', token '.swm_mask_secret($c[$m[3]] ?? '');
      }
      return $on ? implode('; ', $on) : 'none';
    }],

    ['Virtual machines', 'VM handling', ['vmMode','vmPolicies'], function($c) {
      $mode = (string)($c['vmMode'] ?? 'policy');
      if ($mode !== 'policy') return $mode;
      // Per-VM policies are auto-populated for every VM, so the useful figure
      // is how many depart from what the plugin chose for them.
      $n = 0;
      foreach (array_filter(explode(',', (string)($c['vmPolicies'] ?? ''))) as $e) {
        if (strrpos($e, '=') !== false) $n++;
      }
      return 'per VM'.($n ? " ($n set)" : '');
    }],

    ['Actions before sleep', 'NVIDIA GPU sleep fix', ['gpuFix','gpuFailMode'], function($c) {
      if (($c['gpuFix'] ?? '') !== 'yes') return 'off';
      return 'on, '.((($c['gpuFailMode'] ?? '') === 'cancel') ? 'cancel sleep if it fails' : 'sleep anyway if it fails');
    }],
    ['Actions before sleep', 'Run these user scripts before sleep', ['preUserScripts'], function($c) {
      $n = count(array_filter(array_map('trim', explode(',', (string)($c['preUserScripts'] ?? '')))));
      return $n ? "$n script".($n === 1 ? '' : 's') : 'none';
    }],
    ['Actions before sleep', 'Tell me if a script runs longer than', ['userScriptWarnMinutes'], function($c) {
      return ((int)$c['userScriptWarnMinutes'] === 0) ? 'off' : $c['userScriptWarnMinutes'].' min';
    }],
    ['Actions before sleep', 'Give up on scripts after', ['userScriptCeiling'], function($c) {
      return ((int)$c['userScriptCeiling'] === 0) ? 'never' : $c['userScriptCeiling'].' min';
    }],
    ['Actions before sleep', 'Custom script before sleep', ['preScript','preFailMode','preTimeout'], function($c) {
      $s = swm_mask_script($c['preScript'] ?? '');
      if ($s === 'not set') return 'not set';
      return $s.', '.((($c['preFailMode'] ?? '') === 'cancel') ? 'cancels sleep on failure' : 'sleeps anyway on failure')
             .', timeout '.$c['preTimeout'].'s';
    }],
    ['Actions before sleep', 'Wake other devices when sleeping', ['wolRelaySleep'], function($c) {
      return swm_mask_macs($c['wolRelaySleep'] ?? '');
    }],

    ['Actions after wake', 'Restart these containers after waking', ['restartContainers'], function($c) {
      $v = trim((string)($c['restartContainers'] ?? ''));
      return $v === '' ? 'none' : swm_mask_list('container', $v);
    }],
    ['Actions after wake', 'Run these user scripts after waking', ['postUserScripts'], function($c) {
      $n = count(array_filter(array_map('trim', explode(',', (string)($c['postUserScripts'] ?? '')))));
      return $n ? "$n script".($n === 1 ? '' : 's') : 'none';
    }],
    ['Actions after wake', 'Custom script after wake', ['postScript'], function($c) {
      return swm_mask_script($c['postScript'] ?? '');
    }],
    ['Actions after wake', 'Wake other devices after waking', ['wolRelayWake'], function($c) {
      return swm_mask_macs($c['wolRelayWake'] ?? '');
    }],
    ['Actions after wake', 'Network', ['autoneg','dhcpRenew'], function($c) {
      $on = [];
      if (($c['autoneg'] ?? '') === 'yes') $on[] = 'restart autonegotiation';
      if (($c['dhcpRenew'] ?? '') === 'yes') $on[] = 'renew DHCP';
      return $on ? implode(', ', $on) : 'nothing';
    }],
    ['Actions after wake', 'Check the server came back properly', ['healthCheck'], function($c) {
      return ($c['healthCheck'] ?? '') === 'yes' ? 'yes' : 'no';
    }],
    ['Actions after wake', 'Hold-off after wake', ['holdoff'], function($c) {
      return ((int)$c['holdoff'] === 0) ? 'none' : $c['holdoff'].' min';
    }],

    ['Energy and cost', 'Server power draw', ['powerIdleW','powerSleepW'], function($c) {
      $i = trim((string)($c['powerIdleW'] ?? ''));
      if ($i === '') return 'not set';
      return $i.'W idle, '.$c['powerSleepW'].'W asleep';
    }],
    ['Energy and cost', 'Electricity price', ['powerRate','powerCurrency','powerCurrencySymbol'], function($c) {
      // The price belongs in the summary: without it the assistant cannot
      // answer a savings question, even though the user entered it on this
      // very page.
      $r = trim((string)($c['powerRate'] ?? ''));
      if ($r === '') return 'not set';
      $sym = swm_currency_symbol($c);
      return ($sym !== '' ? $sym : '').$r.' per kWh';
    }],

    ['Advanced', 'How disk activity is detected', ['monitorMode'], function($c) { return $c['monitorMode']; }],
    ['Advanced', 'Wake-on-LAN', ['wolOptions'], function($c) {
      $v = trim((string)($c['wolOptions'] ?? ''));
      return $v === '' ? 'not set by the plugin' : 'ethtool wol '.$v;
    }],
    ['Advanced', 'Ollama assistant (experimental)', ['ollamaUrl','ollamaModel'], function($c) {
      $u = trim((string)($c['ollamaUrl'] ?? ''));
      if ($u === '') return 'not set';
      return swm_mask_url($u).(($c['ollamaModel'] ?? '') !== '' ? ', model '.$c['ollamaModel'] : '');
    }],
    ['Advanced', 'Notifications', ['notify'], function($c) { return $c['notify']; }],
    ['Advanced', 'Debug', ['debug'], function($c) {
      $m = ['0'=>'off','1'=>'syslog and flash','2'=>'syslog','3'=>'flash','4'=>'stderr'];
      return $m[(string)$c['debug']] ?? $c['debug'];
    }],
  ];
}

/* Rows that are always shown whatever they are set to, because they are the
 * first thing anybody answering a support question needs and "left at default"
 * is itself the answer often enough to matter. */
function swm_summary_core() {
  return ['Execute function', 'Sleep allowed during', 'Idle time before sleep'];
}

/* Build the summary.
 *
 * Returns ['sections' => [name => [[label, value], ...]], 'legend' => [...],
 *          'defaults' => n] - the caller renders. */
function swm_summary_build($cfg, $defaults, $keepNames = false) {
  swm_mask_reset($keepNames);
  return swm_summary_render($cfg, $defaults);
}

/* The body of the build, without the reset - so a caller assembling a larger
 * document (the export) can seed the masker with learned names first and keep
 * one consistent pseudonym map across settings and diagnostics alike. */
function swm_summary_render($cfg, $defaults, $everything = false) {
  $core = swm_summary_core();
  $sections = []; $unchanged = 0;

  foreach (swm_summary_rows() as $row) {
    [$section, $label, $keys, $render] = $row;
    // A row differs from stock if ANY of its keys do. Rows exist because keys
    // read better together, so they have to be judged together too: "Stay
    // awake while users are connected" changing from its default matters
    // whichever of its three keys did the changing.
    $differs = false;
    foreach ($keys as $k) {
      if (!array_key_exists($k, $defaults)) { $differs = true; break; }
      if ((string)($cfg[$k] ?? '') !== (string)$defaults[$k]) { $differs = true; break; }
    }
    if (!$everything && !$differs && !in_array($label, $core, true)) { $unchanged++; continue; }
    $value = $render($cfg);
    if ($value === null || $value === '') continue;
    $sections[$section][] = [$label, $value];
  }

  return ['sections' => $sections, 'legend' => swm_mask_legend(), 'unchanged' => $unchanged];
}

/* The plain-text rendering that gets copied. Deliberately not markdown: this
 * is pasted into forums whose editors mangle it, and into chat boxes that do
 * not render it at all. Indented plain text survives both. */
function swm_summary_text($built, $version = '') {
  $out = "Sleep & Wake Manager".($version !== '' ? " $version" : '')." - settings summary\n";
  $out .= str_repeat('-', 52)."\n";
  foreach ($built['sections'] as $name => $rows) {
    $out .= "\n$name\n";
    foreach ($rows as $r) $out .= sprintf("  %-38s %s\n", $r[0].':', $r[1]);
  }
  if ($built['unchanged'] > 0) {
    $out .= "\n(".$built['unchanged']." other setting".($built['unchanged'] === 1 ? '' : 's')
          ." left at the default)\n";
  }
  if ($built['legend']) {
    $out .= "\nNames are replaced with placeholders. The key to them is shown\n"
          . "on your own screen only and is deliberately not included here.\n";
  }
  return $out;
}
