<?PHP
/* What the server actually did, worked out from the trace.
 *
 * The trace is one line per minute: "<epoch> <state> <timer> <netKB/s> <win>
 * <blockers>", plus marker lines written between cycles for sleeping, waking
 * and shutting down. Two copies exist - a live one in RAM and a flushed one on
 * flash - and this merges them, because the flush is periodic and the last few
 * minutes only exist in RAM.
 *
 * Everything here is arithmetic on that file. No advice is invented: a finding
 * either falls out of the numbers or is not made.
 */

define('SWM_REP_GAP', 150);   // seconds between lines that still counts as continuous

/* Merge both trace files into one ascending, de-duplicated list of samples.
 * Later files win on a duplicate timestamp, so the live buffer overrides what
 * was flushed earlier for the same minute. */
function swm_report_samples($files, $from = 0, $to = PHP_INT_MAX) {
  $by = [];
  foreach ((array)$files as $f) {
    foreach (@file($f, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES) ?: [] as $line) {
      $p = preg_split('/\s+/', trim($line));
      if (count($p) < 6 || !ctype_digit($p[0])) continue;
      $t = (int)$p[0];
      if ($t < $from || $t > $to) continue;
      $by[$t] = [
        't'   => $t,
        'st'  => $p[1],
        'tm'  => ctype_digit($p[2]) ? (int)$p[2] : 0,
        'kbs' => ctype_digit($p[3]) ? (int)$p[3] : null,
        'win' => $p[4] === '1',
        'why' => $p[5] === '-' ? [] : array_values(array_filter(explode(',', $p[5]))),
      ];
    }
  }
  ksort($by);
  return array_values($by);
}

/* Runs of like minutes, for the strip. Run-length encoding rather than one
 * block per minute because that is what the eye reads anyway - "blocked by the
 * network from 22:10 for 54 minutes" is a thing you can act on, where 54
 * identical one-pixel blocks are not. */
function swm_report_bands($samples) {
  $bands = []; $cur = null; $prev = null;
  foreach ($samples as $s) {
    // Sleeping and being shut down are states that last until the next line,
    // however far away that is. Every other gap is missing data, and has to be
    // shown as missing: a plugin that was not running must never be drawn the
    // same as a plugin that had nothing to report.
    if ($prev !== null && $s['t'] - $prev['t'] > SWM_REP_GAP) {
      $fill = $prev['st'] === 'slept' ? 'slept' : ($prev['st'] === 'off' ? 'off' : 'nodata');
      // Starts a minute after the last line, not on it: that minute already has
      // a band of its own, and counting it at both ends puts every sleep in the
      // report one minute longer than it was.
      $bands[] = ['t' => $prev['t'] + 60, 'end' => $s['t'], 'state' => $fill, 'why' => []];
      $cur = null;
    }
    $key = swm_report_key($s);
    if ($cur !== null && $cur['key'] === $key) {
      $cur['end'] = $s['t'] + 60;
      $bands[count($bands) - 1] = $cur;
    } else {
      $cur = ['t' => $s['t'], 'end' => $s['t'] + 60, 'state' => $s['st'], 'why' => $s['why'], 'key' => $key];
      $bands[] = $cur;
    }
    $prev = $s;
  }
  foreach ($bands as &$b) unset($b['key']);
  unset($b);
  return $bands;
}

function swm_report_key($s) {
  return $s['st'].'|'.implode(',', $s['why']);
}

/* What a stretch of the record means to the person reading the chart.
 *
 * The trace's own state says what the countdown did: "blocked" is a frozen
 * timer, whether a transfer froze it or the schedule did. Drawn as it stands,
 * every hour outside the sleep window looks like a busy server. So the picture
 * is sorted by the question being asked instead - was sleep on offer, and if
 * it was, what happened:
 *
 *   slept, off  the server was down
 *   counting    sleep was allowed and nothing was in the way
 *   held        sleep was allowed and something kept the server awake
 *   closed      outside the sleep hours - the schedule, not a fault
 *   hold        an inhibit: set by hand, or the pause after a wake or a
 *               failed attempt
 *   nodata      nothing was recorded
 *   refused, woke   instants, never a length of time */
function swm_report_show($state, $why) {
  switch ($state) {
    case 'slept': case 'off': case 'nodata': case 'refused': case 'woke': return $state;
    case 'counting': case 'preparing': return 'counting';
    case 'blocked': case 'waiting': break;
    default: return 'nodata';       // a state this reader does not know claims nothing
  }
  if (in_array('schedule', $why, true)) return 'closed';
  if (in_array('inhibit', $why, true)) return 'hold';
  return 'held';
}

/* A check's name as it reads in a sentence. */
function swm_report_cause($k) {
  static $names = [
    'disks' => 'disk activity', 'network' => 'network traffic', 'smb' => 'open SMB files',
    'sessions' => 'a login session', 'hosts' => 'a monitored device', 'vms' => 'a virtual machine',
    'process' => 'a watched process', 'media' => 'media streaming',
    'parity' => 'a parity check or rebuild', 'mover' => 'the mover', 'pools' => 'a storage pool problem',
  ];
  return $names[$k] ?? (string)$k;
}

/* One row per day, midnight to midnight in the server's own timezone, ready to
 * draw: the stretches of that day sorted by swm_report_show, the failed
 * attempts as marks, and a sentence saying how the day went.
 *
 * Neighbouring stretches of one kind are joined. The trace splits "schedule"
 * from "schedule,disks", which matters to the arithmetic and is noise in a
 * picture - a row of slivers with a boundary line every few minutes reads as
 * events that never happened.
 *
 * Days are cut with the calendar rather than by adding 86400 seconds, so the
 * day the clocks change is 23 or 25 hours long instead of sliding every later
 * row an hour sideways. */
function swm_report_days($r, $from, $to) {
  $bands = $r['bands'] ?? [];
  if (!$bands) return [];
  $lo = max($from, $bands[0]['t']);
  $hi = min($to, $bands[count($bands) - 1]['end']);
  $days = [];
  for ($ds = strtotime('today 00:00', $lo) ?: $lo; $ds < $hi && count($days) < 32; $ds = $de) {
    $de = strtotime('+1 day', $ds) ?: $ds + 86400;
    $segs = []; $cause = [];
    $m = ['slept' => 0, 'off' => 0, 'counting' => 0, 'held' => 0, 'closed' => 0, 'hold' => 0, 'nodata' => 0];
    foreach ($bands as $b) {
      $s = max($b['t'], $ds); $e = min($b['end'], $de, $hi);
      if ($e <= $s) continue;
      $show = swm_report_show($b['state'], $b['why']);
      if (!isset($m[$show])) continue;              // a marker: an instant, not a stretch
      $mins = ($e - $s) / 60;
      $m[$show] += $mins;
      $why = [];
      if ($show === 'held') {
        foreach ($b['why'] as $w) { $why[$w] = $mins; $cause[$w] = ($cause[$w] ?? 0) + $mins; }
      }
      $n = count($segs);
      // A cycle line stands for the minute after it, and a sleep can begin
      // inside that minute. The later stretch is the truer one.
      if ($n && $segs[$n - 1]['end'] > $s && $segs[$n - 1]['t'] < $s) $segs[$n - 1]['end'] = $s;
      if ($n && $segs[$n - 1]['show'] === $show && $s - $segs[$n - 1]['end'] <= SWM_REP_GAP) {
        $segs[$n - 1]['end'] = $e;
        foreach ($why as $w => $v) $segs[$n - 1]['why'][$w] = ($segs[$n - 1]['why'][$w] ?? 0) + $v;
      } else {
        $segs[] = ['t' => $s, 'end' => $e, 'show' => $show, 'why' => $why];
      }
    }
    // Clock times are written here, in the server's timezone. The browser may
    // be somewhere else, and a tooltip an hour out from the row it sits on is
    // worse than none.
    foreach ($segs as &$sg) {
      $sg['from'] = date('H:i', $sg['t']);
      $sg['to'] = $sg['end'] >= $de ? '24:00' : date('H:i', $sg['end']);
    }
    unset($sg);
    $marks = [];
    foreach (($r['refusals'] ?? []) as $x) {
      if ($x['t'] >= $ds && $x['t'] < $de) {
        $marks[] = ['t' => $x['t'], 'at' => date('H:i', $x['t']), 'text' => swm_report_refusal($x['code'])];
      }
    }
    foreach ($m as $k => $v) $m[$k] = (int)round($v);
    foreach ($cause as $k => $v) $cause[$k] = (int)round($v);
    arsort($cause);
    foreach ($segs as &$sg) {
      foreach ($sg['why'] as $k => $v) $sg['why'][$k] = max(1, (int)round($v));
      arsort($sg['why']);
    }
    unset($sg);
    $days[] = ['start' => $ds, 'end' => $de, 'label' => date('D j M', $ds),
               'segs' => $segs, 'marks' => $marks, 'minutes' => $m, 'causes' => $cause]
            + swm_report_day_summary($m, $cause, $segs, $marks, $ds, $de);
  }
  return $days;
}

/* How one day went, as a headline and a sentence. The headline answers the
 * only question most people open this tab with - did it sleep - and the
 * sentence says when, or why not. Nothing here is advice: each line is a
 * reading of that day's own minutes. */
function swm_report_day_summary($m, $cause, $segs, $marks, $ds, $de) {
  $span = function($sg) use ($ds, $de) {
    $a = $sg['t'] > $ds ? $sg['from'] : null;
    $b = $sg['end'] < $de ? $sg['to'] : null;
    if ($a !== null && $b !== null) return "$a to $b";
    if ($b !== null) return "until $b";
    if ($a !== null) return "from $a";
    return 'all day';
  };
  $failed = '';
  if ($marks) {
    $n = count($marks);
    $failed = ($n === 1 ? '1 sleep attempt failed' : "$n sleep attempts failed")
            . ': '.$marks[$n - 1]['text'].'.';
  }
  $top = array_key_first($cause);
  $norecord = $m['nodata'] >= 30 ? 'No record for '.swm_report_dur($m['nodata']).'.' : '';
  $allowed = $m['counting'] + $m['held'];
  $join = function($parts) { return trim(implode(' ', array_filter($parts))); };

  if ($m['slept'] > 0 || $m['off'] > 0) {
    $head = []; $spans = [];
    if ($m['slept'] > 0) $head[] = 'Slept '.swm_report_dur($m['slept']);
    if ($m['off'] > 0) $head[] = ($head ? 'shut down for ' : 'Shut down for ').swm_report_dur($m['off']);
    foreach ($segs as $sg) if ($sg['show'] === 'slept' || $sg['show'] === 'off') $spans[] = $span($sg);
    $when = count($spans) > 3 ? 'In '.count($spans).' spells.' : ucfirst(implode(', ', $spans)).'.';
    $kept = ($top !== null && $cause[$top] >= 5)
      ? ucfirst(swm_report_cause($top)).' kept it awake for '.swm_report_dur($cause[$top]).' while sleep was allowed.' : '';
    return ['kind' => 'good', 'head' => implode(', ', $head), 'text' => $join([$when, $failed, $kept, $norecord])];
  }
  if ($marks) {
    return ['kind' => 'warn', 'head' => "Didn't sleep", 'text' => $join([$failed, $norecord])];
  }
  if ($m['held'] > 0) {
    $what = $top !== null
      ? ucfirst(swm_report_cause($top)).' kept it awake for '.swm_report_dur($cause[$top])
      : 'Something kept it awake for '.swm_report_dur($m['held']);
    return ['kind' => 'cause', 'head' => "Didn't sleep", 'text' => $join([
      $what.' of the '.swm_report_dur($allowed).' sleep was allowed.', $norecord])];
  }
  if ($m['counting'] > 0) {
    return ['kind' => 'info', 'head' => "Didn't sleep", 'text' => $join([
      'Sleep was allowed for '.swm_report_dur($allowed).' and nothing was active, but the countdown did not finish.',
      $norecord])];
  }
  $rest = $m['closed'] > 0 ? 'Outside your sleep hours' : 'Sleep was on hold';
  if ($m['nodata'] > $m['closed'] + $m['hold']) {
    return ['kind' => 'none', 'head' => 'No record for '.swm_report_dur($m['nodata']),
            'text' => $m['closed'] + $m['hold'] > 0 ? $rest.' for the rest.' : ''];
  }
  if ($m['closed'] > 0 || $m['hold'] > 0) {
    return ['kind' => 'none', 'head' => 'Sleep not allowed',
            'text' => $join([$rest.' for all of the time recorded.', $norecord])];
  }
  return ['kind' => 'none', 'head' => '', 'text' => ''];
}

/* The shared network floor for the Status page, Report and export.
 *
 * Any blocker other than the network excludes its sample and samples less
 * than three minutes later: the blocked minute and the next two minute samples.
 * This includes schedule and inhibit blockers. The reading is
 * an average over the preceding few minutes and still carries a stream's
 * traffic for as long as that window reaches back into it. Minutes where the
 * network is over the limit are deliberately KEPT - those peaks are the
 * thing the limit exists to catch, and a floor that excluded them would only
 * ever describe the quiet minutes. The median carries "typical" (robust
 * against a handful of bursts), p90 x 1.5 carries the suggestion. */
function swm_report_floor($samples) {
  $vals = []; $dirtyUntil = 0;
  foreach ($samples as $s) {
    $other = array_diff($s['why'], ['network']);
    if ($other) { $dirtyUntil = $s['t'] + 180; continue; }
    if ($s['t'] < $dirtyUntil || $s['kbs'] === null) continue;
    $vals[] = $s['kbs'];
  }
  $n = count($vals);
  if ($n === 0) return null;
  sort($vals);
  $p90 = $vals[min($n - 1, (int)floor($n * 0.9))];
  return [
    'samples' => $n,
    'typical' => $vals[(int)floor($n * 0.5)],
    'p90'     => $p90,
    'peak'    => $vals[$n - 1],
    'suggest' => max(25, (int)ceil($p90 * 1.5 / 25) * 25),
  ];
}

/* The whole report for a period. */
function swm_report_build($samples, $cfg, $from, $to) {
  $r = [
    'from' => $from, 'to' => $to,
    'bands' => swm_report_bands($samples),
    'samples' => count($samples),
    'minutes' => ['slept' => 0, 'counting' => 0, 'blocked' => 0, 'off' => 0, 'nodata' => 0],
    'blockers' => [], 'net' => [], 'findings' => [],
    // eligible: minutes sleep was actually permitted; waived: minutes the
    // schedule or an inhibit had it off the table. Causes are only counted
    // within eligible minutes, and percentages are out of eligible.
    'eligible' => 0, 'waived' => 0, 'refusals' => [], 'floor' => null,
  ];
  if (!$samples) {
    $r['findings'][] = ['kind' => 'info', 'text' => 'Not enough has been recorded yet to draw any conclusions.'];
    return $r;
  }

  foreach ($r['bands'] as $b) {
    $mins = max(1, (int)round(($b['end'] - $b['t']) / 60));
    // A marker line is an instant, not a minute of anything: counting it would
    // quietly inflate whichever bucket it happened to fall into.
    if (!isset($r['minutes'][$b['state']])) continue;
    $r['minutes'][$b['state']] += $mins;
  }

  // Ranked causes. Counted per minute rather than per episode, because a cause
  // that blocks for four hours is not the same problem as one that blocks four
  // times for a minute, and only minutes tell those apart.
  //
  // Counted ONLY across the minutes when sleep was actually permitted - the
  // same rule the daemon's own 24-hour counters follow: the schedule and a
  // manual inhibit are the user saying "not yet", so they are the denominator,
  // never causes. On a server that only sleeps at night, an SMB handle held
  // open all day otherwise tops the ranking with a huge figure that is
  // technically true and practically misleading - most of those minutes, sleep
  // was never on offer. Measured this way there is nothing to filter: the
  // schedule cannot appear as a bar, so no toggle to hide it is needed.
  // Marker lines are instants between cycles, not minutes of anything. They
  // are neither eligible time nor blocking causes, and a "refused" marker
  // carries a failure code in the field where a cycle carries check names -
  // counted blindly it would appear as a bar called "freeze:Radarr".
  $markers = ['slept' => 1, 'woke' => 1, 'off' => 1, 'refused' => 1];
  foreach ($samples as $s) {
    if ($s['st'] === 'refused') {
      $r['refusals'][] = ['t' => $s['t'], 'code' => $s['why'][0] ?? 'unknown'];
    }
    if ($s['kbs'] !== null) $r['net'][] = [$s['t'], $s['kbs']];
    if (isset($markers[$s['st']])) continue;
    $waived = false;
    foreach ($s['why'] as $w) {
      if ($w === 'schedule' || $w === 'inhibit') { $waived = true; break; }
    }
    if ($waived) { $r['waived']++; continue; }
    $r['eligible']++;
    foreach ($s['why'] as $w) $r['blockers'][$w] = ($r['blockers'][$w] ?? 0) + 1;
  }
  arsort($r['blockers']);

  $r['floor'] = swm_report_floor($samples);
  $r['findings'] = swm_report_findings($samples, $r, $cfg);
  return $r;
}

/* Sentences that follow from the numbers, most useful first. Each one has to
 * survive the same test: could somebody act on it? "The server was busy" is
 * true of every server and helps nobody. */
function swm_report_findings($samples, $r, $cfg) {
  $out = [];
  $idle = max(1, (int)($cfg['idleMinutes'] ?? 30));
  $total = max(1, count($samples));

  if ($r['minutes']['slept'] > 0) {
    $out[] = ['kind' => 'good', 'text' => sprintf(
      'The server slept for %s in this period.', swm_report_dur($r['minutes']['slept']))];
  }

  // The countdown's best run is the single most diagnostic number here: it says
  // how close this server ever got, which turns "it never sleeps" into a
  // distance. A window can set its own idle time, so there is no single
  // requirement to quote here - only the minimum minutes remaining any
  // sample ever reached, however long that window's own countdown was.
  $best = null; $bestAt = 0;
  foreach ($samples as $s) {
    if ($s['st'] === 'counting' && ($best === null || $s['tm'] < $best)) { $best = $s['tm']; $bestAt = $s['t']; }
  }
  if ($r['minutes']['slept'] === 0 && $best !== null) {
    $out[] = ['kind' => 'info', 'text' => sprintf(
      'The countdown got to within %d minutes of finishing at best, at %s.', $best, date('H:i', $bestAt))];
  }

  // A refused suspend outranks every blocking cause. Everything worked - the
  // conditions were met, the pipeline ran, the GPU came down - and the kernel
  // still said no. Somebody watching a countdown reach zero and nothing happen
  // deserves the kernel's own answer, not silence.
  if ($r['refusals']) {
    $n = count($r['refusals']);
    $last = end($r['refusals']);
    $out[] = ['kind' => 'warn', 'text' => sprintf(
      'Sleep was refused by the kernel %s in this period. The last was on %s at %s: %s.',
      $n === 1 ? 'once' : "$n times", date('D j M', $last['t']), date('H:i', $last['t']),
      swm_report_refusal($last['code']))];
  }

  // The top cause. The blockers tally already contains only minutes when sleep
  // was permitted, so the schedule cannot appear here and the percentage is out
  // of the time sleep was actually on offer - "44% of the period" on a server
  // that only sleeps at night would mostly measure the schedule, not the cause.
  $eligible = max(1, (int)$r['eligible']);
  $top = array_key_first($r['blockers']);
  if ($top !== null) {
    $mins = $r['blockers'][$top];
    $pct = (int)round($mins * 100 / $eligible);
    $out[] = ['kind' => 'cause', 'text' => sprintf(
      '%s kept the server awake for %s - %d%% of the time sleep was allowed.',
      ucfirst(swm_report_cause($top)), swm_report_dur($mins), $pct)];
  }

  // The schedule is worth one sentence of its own, because it is not a fault:
  // it is the plugin doing exactly what it was told, and sending somebody
  // hunting for a busy disk when their own window is shut wastes their evening.
  if ($r['waived'] > $total * 0.5) {
    $quiet = swm_report_quiet_outside($samples);
    $t = 'Your schedule didn\'t allow sleep for most of this period. That\'s your setting, not a fault.';
    if ($quiet['minutes'] >= $idle) {
      $t .= sprintf(' The server was otherwise idle for %s from %s, which is outside your sleep window.',
        swm_report_dur($quiet['minutes']), date('H:i', $quiet['from']));
    }
    $out[] = ['kind' => 'info', 'text' => $t];
  }

  // Network advice, and the one number in this file that has to be derived
  // carefully. A suggestion based on the highest traffic ever seen would be set
  // by a single file copy and let the server sleep in the middle of real work;
  // one based on all traffic averages the busy hours into the quiet ones.
  //
  // The basis is the floor: minutes when nothing else was going on, so the only
  // traffic was whatever this server does when it is doing nothing. That is the
  // figure a limit has to clear, and it is measurable only because the trace
  // records what else was blocking at the same time.
  $lim = (int)($cfg['netThresholdKB'] ?? 0);
  $fl = $r['floor'] ?? null;
  if (($r['blockers']['network'] ?? 0) > 0 && $lim > 0 && $fl && $fl['samples'] >= 20) {
    $out[] = ['kind' => 'cause', 'text' => $fl['typical'] > $lim
      ? sprintf('Your network limit of %d KB/s is below what this server does when nothing else is '.
                'happening - traffic sat around %d KB/s and reached %d. The countdown can never finish '.
                'while that is true. Try %d KB/s.', $lim, $fl['typical'], $fl['peak'], $fl['suggest'])
      : sprintf('Network traffic went over your %d KB/s limit for %s. With nothing else running it sits '.
                'around %d KB/s and reaches %d. Try %d KB/s.', $lim,
                swm_report_dur($r['blockers']['network']), $fl['typical'], $fl['peak'], $fl['suggest'])];
  }

  foreach ($r['blockers'] as $w => $mins) {
    if (!preg_match('/^disk\d+$/', $w) || $mins < 5) continue;
    $out[] = ['kind' => 'cause', 'text' => sprintf(
      '%s was busy for %s. If that disk is always in use, set "Wait for array disk inactivity" to '.
      '"Yes, except some disks" and tick it.', $w, swm_report_dur($mins))];
  }

  if ($r['minutes']['nodata'] > 60) {
    $out[] = ['kind' => 'warn', 'text' => sprintf(
      'Nothing was recorded for %s of this period.', swm_report_dur($r['minutes']['nodata']))];
  }

  if (!$out) $out[] = ['kind' => 'info', 'text' => 'Not enough has been recorded yet to draw any conclusions.'];
  return $out;
}

/* The longest stretch with nothing blocking except the schedule - which is to
 * say, when this server would have slept if it had been allowed to. It is the
 * best suggestion the report can make, and it is only computable because the
 * daemon records cycles outside the window instead of discarding them. */
function swm_report_quiet_outside($samples) {
  $best = ['minutes' => 0, 'from' => 0];
  $run = 0; $start = 0; $prev = null;
  foreach ($samples as $s) {
    $onlySchedule = $s['why'] === ['schedule'] || $s['why'] === [];
    $broken = $prev !== null && $s['t'] - $prev['t'] > SWM_REP_GAP;
    if ($onlySchedule && !$broken) {
      if ($run === 0) $start = $s['t'];
      $run++;
      if ($run > $best['minutes']) $best = ['minutes' => $run, 'from' => $start];
    } else {
      $run = $onlySchedule ? 1 : 0;
      if ($run === 1) $start = $s['t'];
    }
    $prev = $s;
  }
  return $best;
}

/* Spans when sleep was off the table - the schedule shut, or an inhibit held.
 * Rendered as dimming over the day rows, so nobody reads a busy stretch as a
 * fault when it was their own "not yet".
 *
 * Derived from the per-minute record rather than by recomputing the schedule,
 * which is what makes any window shape free: split windows, day rules, DST -
 * every minute already carries the daemon's own judgement at the time. It is
 * also more honest than recomputation: change the schedule at lunchtime and
 * this shows what was allowed WHEN it happened, not what today's settings
 * would retroactively claim.
 *
 * A gap in the samples ends a span: sleeping, powered off and not-running
 * minutes make no claim either way, and dimming them would assert something
 * the record does not say. */
function swm_report_waived_spans($samples) {
  $spans = []; $cur = null; $prev = null;
  foreach ($samples as $s) {
    $waived = in_array('schedule', $s['why'], true) || in_array('inhibit', $s['why'], true);
    $broken = $prev !== null && $s['t'] - $prev['t'] > SWM_REP_GAP;
    if ($waived && !$broken && $cur !== null) {
      $cur[1] = $s['t'] + 60;
      $spans[count($spans) - 1] = $cur;
    } elseif ($waived) {
      $cur = [$s['t'], $s['t'] + 60];
      $spans[] = $cur;
    } else {
      $cur = null;
    }
    $prev = $s;
  }
  return $spans;
}

/* Fewer, coarser network points for a long period. Each bucket keeps its peak
 * rather than its average: a burst that crossed the limit is the entire reason
 * anybody is reading this chart, and averaging is how you lose it. */
function swm_report_downsample($net, $bucket) {
  if (!$net || $bucket < 60) return $net;
  $out = []; $slot = null; $peak = 0;
  foreach ($net as $p) {
    $b = intdiv($p[0], $bucket) * $bucket;
    if ($slot === null) { $slot = $b; $peak = $p[1]; continue; }
    if ($b !== $slot) { $out[] = [$slot, $peak]; $slot = $b; $peak = $p[1]; continue; }
    if ($p[1] > $peak) $peak = $p[1];
  }
  if ($slot !== null) $out[] = [$slot, $peak];
  return $out;
}

/* A trace failure code back into words. The trace stores "freeze:Radarr"
 * because its six-field format allows no spaces; this is the other half. */
function swm_report_refusal($code) {
  [$kind, $what] = array_pad(explode(':', (string)$code, 2), 2, '');
  switch ($kind) {
    case 'freeze': return sprintf('%s would not pause', $what !== '' ? $what : 'a program');
    case 'device': return sprintf('the device %s refused to suspend', $what !== '' ? $what : 'unknown');
    case 'memory': return 'there was not enough free memory';
    case 'workqueue': return $what === 'cifs-reconnect'
      ? 'a network-share reconnect prevented suspend. Check disconnected SMB mounts'
      : 'remaining kernel work would not pause';
    default:       return 'the kernel gave no reason';
  }
}

function swm_report_dur($mins) {
  $mins = (int)$mins;
  if ($mins < 60) return $mins.($mins === 1 ? ' minute' : ' minutes');
  $h = intdiv($mins, 60); $m = $mins % 60;
  return $m ? "{$h}h {$m}m" : "{$h}h";
}
