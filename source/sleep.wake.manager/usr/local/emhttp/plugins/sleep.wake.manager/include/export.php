<?PHP
/* Everything the plugin knows, as one markdown document a person can hand to
 * an AI model and get real help back.
 *
 * The audience is a frontier model the user pastes this into - so the document
 * opens with the instructions the model needs, carries a glossary of this
 * plugin's concepts (a model cannot know our gate-versus-activity distinction
 * or what "eligible time" means), and states its own grounding rule: only
 * numbers present in the data may be cited. The same bundle, unmasked, feeds
 * the local Ollama assistant - it is the collector built once.
 *
 * Everything leaves through include/mask.php. The masker is seeded with every
 * name the system knows (containers, VMs, pools, shares, users, hosts, open
 * files) as CANDIDATES, so a name appearing anywhere in free text - a check
 * reason, a finding, a kernel refusal - is replaced consistently, while the
 * legend contains only names the document actually uses.
 */
require_once __DIR__ . '/mask.php';
require_once __DIR__ . '/summary.php';
require_once __DIR__ . '/report.php';
require_once __DIR__ . '/knowledge.php';

/* $data keys (all optional except cfg/defaults):
 *   version, unraid, kernel, memSleep    - strings
 *   cfg, defaults                        - config arrays
 *   status                               - decoded status.json
 *   checks                               - decoded `sleepwake check` checks[]
 *   ready                                - decoded `sleepwake ready` checks[]
 *   report                               - swm_report_build() result
 *   periodDays, from, to                 - the report period
 *   dayRows                              - [[label, downMin, keptAwakeMin, noRecordMin, summary], ...]
 *   attr                                 - ["name kbs", ...] busiest right now
 *   history                              - ["<epoch> <text>", ...]
 *   monitorWould                         - int
 *   names                                - [category => [name, ...]] to learn
 */
function swm_export_build($data, $keepNames = false, $withPrompt = true) {
  swm_mask_reset($keepNames);
  foreach (($data['names'] ?? []) as $cat => $list) swm_mask_learn($cat, $list);

  $t = [];
  // The Ollama assistant supplies its own system prompt and takes the
  // document without this one - two prompts in one context argue.
  if ($withPrompt) $t[] = swm_export_prompt();
  $t[] = swm_export_glossary();
  // Static plugin knowledge: wake commands, the settings catalog, pitfalls.
  // MACs go in real for the unmasked (local) build and as a Guide-tab pointer
  // for the masked one - the vendor half of a MAC identifies hardware.
  $t[] = swm_knowledge_text($keepNames ? ($data['macs'] ?? []) : []);
  $t[] = swm_export_server($data);
  $t[] = swm_export_settings($data);
  $t[] = swm_export_now($data);
  $t[] = swm_export_period($data);
  $t[] = swm_export_timeline($data);
  $t[] = swm_export_ready($data);
  $t[] = swm_export_history($data);

  $legend = swm_mask_legend();
  if ($legend && !$keepNames) {
    $t[] = "*Names in this document are consistent pseudonyms (container-1, pool-1, "
         . "user-1...). The same pseudonym always means the same thing. The mapping "
         . "back to real names exists only on the owner's screen.*\n";
  }
  return ['text' => implode("\n", array_filter($t)), 'legend' => $legend];
}

function swm_export_prompt() {
  return <<<'MD'
# Please help me get my Unraid server to sleep

You are looking at a diagnostic bundle from Sleep & Wake Manager, an Unraid
plugin that suspends a home server (S3 suspend-to-RAM) when it is idle and
wakes it on schedule or by wake-on-LAN. Something is stopping this server
sleeping as much as it should, and your job is to work out what and say how to
fix it.

Ground rules:

1. Only cite numbers that appear in this document. Never estimate, never
   invent a measurement, never claim a figure this data does not contain.
2. When you suggest changing a setting, name it exactly as it appears in the
   Settings section here, and give the specific value to try.
3. Distinguish clearly between: things the user told the plugin to do (a
   schedule is not a fault), things using the server (real activity), and
   things going wrong (a refused suspend is going wrong).
4. If the data is insufficient to answer something, say so rather than
   guessing. More days of data may simply be needed.
5. Give the most likely single cause first, then anything secondary.
6. Each check's kind - gate or activity - is stated in the data and is
   authoritative. Do not reclassify a check when explaining behaviour.
MD;
}

function swm_export_glossary() {
  return <<<'MD'
## How to read this data

- The plugin counts down an idle timer once per minute. A **gate** (schedule,
  parity, mover, VMs, processes, media, network, storage pools) FREEZES the
  countdown; an **activity** check (disks, sessions, SMB files, monitored
  hosts) RESETS it to the start. One busy minute therefore costs a minute if
  it is a gate, but the whole countdown if it is an activity.
- **Eligible time** is the minutes when sleep was actually permitted - the
  schedule window open and no manual inhibit. Blocking causes are counted only
  within eligible time, and percentages are out of it. The schedule can never
  appear as a cause: it is the user's own decision.
- The **network floor** is what this server's traffic sits at when nothing
  else is happening. A network limit set below the floor can never be met and
  the countdown can never finish. The suggested limit is derived from the
  floor, not the peak - a limit above every peak would let the server sleep
  mid-transfer.
- A **refused suspend** means every condition was met, the pre-sleep pipeline
  ran, and the kernel itself rejected the suspend - with the reason quoted
  from the kernel log.
- **Monitor mode**, if shown, means the plugin watches and records but never
  actually suspends.
MD;
}

function swm_export_server($d) {
  $out = "## Server\n\n";
  $out .= "- Unraid ".($d['unraid'] ?? 'unknown').", kernel ".($d['kernel'] ?? 'unknown')."\n";
  $out .= "- Sleep & Wake Manager ".($d['version'] ?? 'unknown')."\n";
  foreach (($d['gpus'] ?? []) as $g) $out .= "- Display adapter: ".swm_mask_text($g)."\n";
  if (($d['memSleep'] ?? '') !== '') {
    $ms = trim($d['memSleep']);
    $out .= "- /sys/power/mem_sleep: `$ms`"
          . (strpos($ms, '[deep]') !== false ? " (true suspend-to-RAM selected)" : " (deep sleep NOT selected)")."\n";
  }
  return $out;
}

function swm_export_settings($d) {
  // The assistant gets every row with its current value - "what is my idle
  // time set to?" deserves an answer even at the default. The paste-into-a-
  // forum export keeps changed-only, because there brevity is the feature.
  $all = !empty($d['assistant']);
  $built = swm_summary_render($d['cfg'] ?? [], $d['defaults'] ?? [], $all);
  $out = "## Settings (current values)\n\n";
  if (!$all) $out .= "Only settings changed from the plugin's defaults are listed, plus the core three.\n\n";
  foreach ($built['sections'] as $name => $rows) {
    $out .= "**$name**\n";
    foreach ($rows as $r) $out .= "- ".$r[0].": ".$r[1]."\n";
  }
  if ($built['unchanged'] > 0) $out .= "\n(".$built['unchanged']." other settings left at the default)\n";
  // Which VM does what: "per VM (8 set)" answers nothing about YOUR Windows VM.
  $pol = trim((string)(($d['cfg'] ?? [])['vmPolicies'] ?? ''));
  if ($all && $pol !== '') {
    $out .= "\nPer-VM policies: ";
    $parts = [];
    foreach (array_filter(explode(',', $pol)) as $e) {
      $pos = strrpos($e, '=');
      if ($pos === false) continue;
      $parts[] = swm_mask_text(substr($e, 0, $pos)).'='.substr($e, $pos + 1);
    }
    $out .= implode(', ', $parts)."\n";
  }
  return $out;
}

function swm_export_now($d) {
  $s = $d['status'] ?? null;
  $out = "## Right now\n\n";
  if (!$s) return $out."The service is not running, so there is no live state.\n";
  // The clock facts. Without them "when will it next sleep?" can only be
  // answered generically - a model that knows the window's hours but not the
  // time gives a right answer that is no use to anyone.
  $out .= "- Server local time: ".date('D j M H:i')."\n";
  $idleNow = $s['windowIdle'] ?? ($s['idleMinutes'] ?? null);
  $out .= "- State: ".($s['state'] ?? 'unknown')
        . (isset($s['timer']) && $idleNow !== null ? " (countdown ".$s['timer']." of ".$idleNow." min remaining)" : "")."\n";
  if (($s['action'] ?? '') !== '') $out .= "- Action the schedule takes now: ".$s['action']."\n";
  if (($s['windowNextAction'] ?? '') !== '' && ($s['windowNextAction'] ?? '') !== 'none') $out .= "- After the next boundary: ".$s['windowNextAction']."\n";
  $ws = $s['windowState'] ?? '';
  $wa = (int)($s['windowAt'] ?? 0);
  if ($ws === 'always') $out .= "- Sleep window: always allowed\n";
  elseif ($ws === 'open' && $wa > 0) $out .= "- Sleep window: open now, closes ".date('D H:i', $wa)."\n";
  elseif ($ws === 'shut' && $wa > 0) $out .= "- Sleep window: shut, next opens ".date('D H:i', $wa)."\n";
  $nw = (int)($s['nextWake'] ?? 0);
  if ($nw > 0) {
    $lab = (string)($s['nextWakeLabel'] ?? '');
    $labs = [',safety' => ' (safety net)', ',switchover' => ' (to shut down)'];
    $out .= "- Next programmed wake: ".date('D H:i', $nw).($labs[$lab] ?? ($lab !== '' ? " ($lab)" : ''))."\n";
  }
  if (($s['monitor'] ?? '') === 'yes') $out .= "- Monitor mode is ON - the plugin never actually suspends\n";
  if (($s['hold'] ?? '') !== '') $out .= "- Holding off: ".swm_mask_text($s['hold'])."\n";
  if (($s['lastFail'] ?? '') !== '' && (int)($s['lastFailAt'] ?? 0) > 0) {
    $out .= "- Last refused suspend (".date('Y-m-d H:i', (int)$s['lastFailAt'])."): ".swm_mask_text($s['lastFail'])."\n";
  }
  foreach (($d['checks'] ?? []) as $c) {
    if (($c['state'] ?? '') === 'ok') continue;
    $out .= "- Check `".($c['name'] ?? '?')."` (".($c['kind'] ?? '?').") is ".$c['state']
          . (($c['reason'] ?? '') !== '' ? ": ".swm_mask_text($c['reason']) : "")."\n";
  }
  if (($d['attr'] ?? [])) {
    $out .= "\nBusiest containers/VMs on the network in the last few minutes:\n";
    foreach (array_slice($d['attr'], 0, 5) as $line) {
      $p = preg_split('/\s+/', trim($line));
      if (count($p) >= 2) $out .= "- ".swm_mask_text($p[0]).": ".$p[1]." KB/s\n";
    }
  }
  return $out;
}

function swm_export_period($d) {
  $r = $d['report'] ?? null;
  if (!$r) return '';
  $days = (int)($d['periodDays'] ?? 1);
  $out = "## The last ".($days === 1 ? "24 hours" : "$days days")
       . (isset($d['from'], $d['to']) ? " (".date('Y-m-d H:i', $d['from'])." to ".date('Y-m-d H:i', $d['to']).")" : "")."\n\n";

  $out .= "### What the plugin concluded\n\n";
  foreach (($r['findings'] ?? []) as $f) $out .= "- [".($f['kind'] ?? 'info')."] ".swm_mask_text($f['text'])."\n";

  $out .= "\n### Time accounting\n\n";
  $out .= "- Sleep was permitted for ".swm_report_dur($r['eligible'] ?? 0)
        . " and off the table (schedule or inhibit) for ".swm_report_dur($r['waived'] ?? 0)."\n";
  $out .= "- Asleep ".swm_report_dur($r['minutes']['slept'] ?? 0)
        . ", plugin not running ".swm_report_dur($r['minutes']['nodata'] ?? 0)."\n";
  if (($d['monitorWould'] ?? 0) > 0) $out .= "- Monitor mode would have slept ".$d['monitorWould']." time(s)\n";
  // The plugin's own arithmetic, so a savings question is answered from a
  // measured figure rather than by asking a small model to do energy maths.
  $sv = $d['savings'] ?? null;
  if ($sv && (int)($sv['slept'] ?? 0) > 0 && !empty($sv['havePower'])) {
    $out .= "- Measured savings, all time since ".date('j M Y', (int)$sv['since']).": "
          . swm_report_dur((int)($sv['slept'] / 60))." asleep, ".$sv['kwh']." kWh saved"
          . ($sv['cost'] !== null ? " (".$sv['symbol'].$sv['cost']." at the configured price)" : " (no electricity price configured)")."\n";
  }

  if (($r['blockers'] ?? [])) {
    $out .= "\n### What blocked sleep, while it was allowed\n\n| Cause | Minutes |\n|---|---|\n";
    foreach ($r['blockers'] as $k => $v) $out .= "| ".swm_mask_text($k)." | $v |\n";
  }

  if (($r['refusals'] ?? [])) {
    $out .= "\n### Refused suspends\n\n";
    foreach ($r['refusals'] as $x) {
      $out .= "- ".date('Y-m-d H:i', $x['t']).": ".swm_mask_text(swm_report_refusal($x['code']))."\n";
    }
  }

  if (($d['dayRows'] ?? [])) {
    $out .= "\n### Day by day\n\n| Day | Asleep or off | Kept awake while sleep was allowed | No record | Summary |\n|---|---|---|---|---|\n";
    foreach ($d['dayRows'] as $row) {
      $out .= "| ".$row[0]." | ".swm_report_dur($row[1])." | ".swm_report_dur($row[2])." | ".swm_report_dur($row[3])
            . " | ".swm_mask_text($row[4] ?? '')." |\n";
    }
  }

  $fl = $r['floor'] ?? null;
  if ($fl) {
    $out .= "\n### Network floor\n\nMeasured over ".$fl['samples']." minutes when sleep was allowed and "
          . "nothing but the network itself was happening: typically (median) ".$fl['typical']." KB/s, "
          . "9 minutes in 10 under ".$fl['p90']." KB/s, busiest single minute ".$fl['peak']." KB/s. "
          . "These are the same figures the findings above are derived from.\n";
  }
  return $out;
}

function swm_export_ready($d) {
  $checks = $d['ready'] ?? [];
  if (!$checks) return '';
  // For the assistant an ok check is one line: its detail is reassurance
  // prose written for humans, ~700 characters to explain a green tick, and on
  // a 12 GB card that is prefill spent on nothing. The knowledge section
  // carries the underlying facts (ErP, RTC, WOL) permanently instead.
  // Warnings and failures keep their detail - that text is the diagnosis.
  $compact = !empty($d['assistant']);
  $out = "## Hardware readiness\n\n";
  foreach ($checks as $c) {
    $state = $c['state'] ?? '?';
    $keep = !$compact || $state !== 'ok';
    $out .= "- [$state] ".swm_mask_text($c['title'] ?? '')
          . ($keep && ($c['detail'] ?? '') !== '' ? " - ".swm_mask_text($c['detail']) : "")."\n";
  }
  return $out;
}

/* The last 24 hours as a sequence, because "what happened last night at four
 * in the morning?" is the most natural forensic question there is and day
 * totals cannot answer it. Runs shorter than ten minutes are skipped (except
 * sleeps and refusals, which matter at any length) and the list is capped -
 * the assistant reasons worse with more lines, not better. */
function swm_export_timeline($d) {
  $r = $d['report'] ?? null;
  if (!$r || empty($r['bands'])) return '';
  $to = (int)($d['to'] ?? time());
  $from = $to - 86400;
  $lines = [];
  foreach ($r['bands'] as $b) {
    if ($b['end'] <= $from) continue;
    $mins = (int)round(($b['end'] - $b['t']) / 60);
    $keep = $b['state'] === 'slept' || $mins >= 10;
    if (!$keep) continue;
    $why = $b['why'] ? ' ('.swm_mask_text(implode(', ', $b['why'])).')' : '';
    $lines[] = "- ".date('D H:i', max($b['t'], $from))."-".date('H:i', $b['end']).": ".$b['state'].$why;
  }
  foreach (($r['refusals'] ?? []) as $x) {
    if ($x['t'] >= $from) $lines[] = "- ".date('D H:i', $x['t']).": SLEEP REFUSED - ".swm_mask_text(swm_report_refusal($x['code']));
  }
  if (!$lines) return '';
  sort($lines);
  $lines = array_slice($lines, -20);
  return "### Timeline, last 24 hours\n\n".implode("\n", $lines)."\n";
}

function swm_export_history($d) {
  $lines = $d['history'] ?? [];
  if (!$lines) return '';
  $out = "## Recent events\n\n";
  foreach (array_slice($lines, -20) as $l) {
    $p = explode(' ', trim($l), 2);
    if (count($p) < 2 || !ctype_digit($p[0])) continue;
    $out .= "- ".date('Y-m-d H:i', (int)$p[0]).": ".swm_mask_text($p[1])."\n";
  }
  return $out;
}
