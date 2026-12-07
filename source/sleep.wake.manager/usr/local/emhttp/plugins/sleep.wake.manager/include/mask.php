<?PHP
/* Turning what this plugin knows into something safe to hand somebody else.
 *
 * Two destinations, one module. A settings summary gets pasted into a public
 * forum; a diagnostic bundle gets pasted into a frontier model. Both leave the
 * machine, so both go through here, and building it once is the only way the
 * two can never drift apart.
 *
 * Three rules, in order of how much they matter:
 *
 * 1. A secret is NEVER emitted, in any mode. Tokens, API keys and script
 *    bodies have no diagnostic value that could justify the risk, so they are
 *    replaced by a statement that they exist. This is not affected by the
 *    opt-out: there is no legitimate reason to paste a Plex token anywhere.
 *
 * 2. A name is replaced by a stable pseudonym. Stable is the whole trick -
 *    "container-3" has to mean the same container everywhere in the document,
 *    or the relationships that make the data worth reading are destroyed.
 *    The legend mapping them back is shown only on the user's own screen.
 *
 * 3. Anything generic is left alone. disk1, parity, eth0 and bond0 are the
 *    same on every Unraid server on earth; masking them would cost clarity
 *    and buy nothing. What is masked is what the user chose: pool names,
 *    container names, VM names, share names, hostnames, files.
 *
 * The opt-out (real names, rule 2 disabled) exists because a frontier model
 * genuinely advises better when it knows "Plex" rather than "container-3".
 * Rule 1 stands regardless.
 */

function &swm_mask_state() {
  static $s = ['keep' => false, 'maps' => [], 'seq' => [], 'cand' => []];
  return $s;
}

/* Start a fresh document. $keepNames = true is the user's explicit opt-out. */
function swm_mask_reset($keepNames = false) {
  $s = &swm_mask_state();
  $s = ['keep' => (bool)$keepNames, 'maps' => [], 'seq' => [], 'cand' => []];
}

/* Teach the masker names that MIGHT appear in free text - every container on
 * the box, every VM, every share - without assigning pseudonyms yet.
 *
 * The distinction matters for the legend. Registering every container up
 * front would put thirty entries in the key when the document mentions two,
 * and a reader deciphering a legend that is mostly noise gives up on it. A
 * candidate is only promoted to a pseudonym the first time it is actually
 * seen in text, so the legend is exactly the names the document uses. */
function swm_mask_learn($cat, $names) {
  $s = &swm_mask_state();
  foreach ((array)$names as $n) {
    $n = trim((string)$n);
    if ($n !== '' && strlen($n) >= 2) $s['cand'][$n] = $cat;
  }
}

function swm_mask_keeps_names() {
  $s = &swm_mask_state();
  return $s['keep'];
}

/* A stable pseudonym for one name within a category.
 *
 * Numbering is per category and in first-seen order, so a document reads
 * container-1, container-2 rather than by some internal ordering nobody can
 * follow. The same real name always returns the same pseudonym. */
function swm_mask_name($cat, $real) {
  $real = (string)$real;
  if ($real === '') return '';
  $s = &swm_mask_state();
  if ($s['keep']) return $real;
  if (!isset($s['maps'][$cat])) { $s['maps'][$cat] = []; $s['seq'][$cat] = 0; }
  if (!isset($s['maps'][$cat][$real])) {
    $s['maps'][$cat][$real] = $cat.'-'.(++$s['seq'][$cat]);
  }
  return $s['maps'][$cat][$real];
}

/* A comma-separated list of names, masked one by one. */
function swm_mask_list($cat, $csv, $sep = ', ') {
  $out = [];
  foreach (array_filter(array_map('trim', explode(',', (string)$csv))) as $n) {
    $out[] = swm_mask_name($cat, $n);
  }
  return implode($sep, $out);
}

/* Rule 1. Never the value - only whether there is one. */
function swm_mask_secret($v) {
  return ((string)$v === '') ? 'not set' : 'set';
}

/* A URL keeps only what is diagnostically useful: the scheme and the port.
 * The port identifies the service (32400 is Plex, 8096 Jellyfin) and is worth
 * having; the host is either a private address or an internal hostname, and
 * is worth nothing to a reader who cannot reach it anyway. */
function swm_mask_url($v) {
  $v = trim((string)$v);
  if ($v === '') return 'not set';
  if (swm_mask_keeps_names()) return $v;
  $p = @parse_url($v);
  if (!$p || !isset($p['scheme'])) return 'set';
  return $p['scheme'].'://…'.(isset($p['port']) ? ':'.$p['port'] : '');
}

/* A script body is a secret by rule 1 - it can contain anything, including
 * credentials the user pasted in years ago. Its size is the only fact worth
 * reporting, and it is genuinely useful: "set, 40 lines" versus "set, 2 lines"
 * changes what somebody suspects when a pre-sleep script times out. */
function swm_mask_script($v) {
  $v = (string)$v;
  if (trim($v) === '') return 'not set';
  $decoded = rawurldecode($v);
  $lines = substr_count(rtrim($decoded, "\n"), "\n") + 1;
  return sprintf('set, %d line%s', $lines, $lines === 1 ? '' : 's');
}

/* MAC addresses identify hardware and their vendor prefix identifies the
 * make, so only the shape is kept - enough to say "three devices are woken",
 * nothing that helps anyone find them. */
function swm_mask_macs($csv) {
  $n = count(array_filter(array_map('trim', explode(',', (string)$csv))));
  if ($n === 0) return 'not set';
  return sprintf('%d device%s', $n, $n === 1 ? '' : 's');
}

/* Addresses and hostnames alike. An IP on a home LAN is not a secret in the
 * way a token is, but it is exactly the kind of detail self-hosters do not
 * want in a forum post, and the count carries the diagnostic weight. */
function swm_mask_hosts($csv) {
  $list = array_filter(array_map('trim', explode(',', (string)$csv)));
  if (!$list) return 'not set';
  if (swm_mask_keeps_names()) return implode(', ', $list);
  $out = [];
  foreach ($list as $h) $out[] = swm_mask_name('host', $h);
  return implode(', ', $out);
}

/* Unraid's own slot names are identical on every server, so they stay. A pool
 * name is chosen by the user, so it does not. */
function swm_mask_disk($name) {
  $name = trim((string)$name);
  if ($name === '') return '';
  if (preg_match('/^(disk[0-9]+|parity[0-9]*|cache)$/i', $name)) return $name;
  return swm_mask_name('pool', $name);
}

function swm_mask_disks($csv) {
  $out = [];
  foreach (array_filter(array_map('trim', explode(',', (string)$csv))) as $d) $out[] = swm_mask_disk($d);
  return $out ? implode(', ', $out) : 'not set';
}

/* The legend, for the user's own screen only. Never part of anything meant to
 * be pasted elsewhere - it is precisely the key that undoes the masking. */
function swm_mask_legend() {
  $s = &swm_mask_state();
  $out = [];
  foreach ($s['maps'] as $cat => $m) {
    foreach ($m as $real => $pseudo) $out[] = ['pseudo' => $pseudo, 'real' => $real, 'kind' => $cat];
  }
  usort($out, function($a, $b) { return strcmp($a['pseudo'], $b['pseudo']); });
  return $out;
}

/* Free text that may contain names the rest of this module has already seen -
 * a blocking reason like "network 242 KB/s - mostly paperless-ngx", or
 * "1 open SMB file - film.mkv (example-user on example-client)".
 *
 * Deliberately replaces only names already known to the legend, longest first
 * so a name that contains another is not half-substituted. It does not try to
 * guess at unknown names: a regex loose enough to catch every possible name
 * would mangle ordinary words, and a sentence that has been quietly corrupted
 * is worse than one that was never masked, because nobody can tell. Callers
 * feed the known names in first - which they do, since the config is rendered
 * before the diagnostics. */
function swm_mask_lookup($real) {
  $s = &swm_mask_state();
  foreach ($s['maps'] as $m) { if (isset($m[$real])) return $m[$real]; }
  return null;
}

function swm_mask_text($text) {
  $s = &swm_mask_state();
  $text = (string)$text;
  if ($s['keep'] || $text === '') return $text;
  // Registered names and learned candidates together, longest first so a name
  // containing another is never half-substituted. A candidate found in the
  // text is promoted to a real pseudonym at that moment - which registers it
  // in the legend - and an unseen candidate never appears anywhere.
  $pairs = [];
  foreach ($s['maps'] as $m) foreach ($m as $real => $pseudo) $pairs[$real] = true;
  foreach ($s['cand'] as $real => $cat) $pairs[$real] = true;
  uksort($pairs, function($a, $b) { return strlen($b) - strlen($a); });
  foreach ($pairs as $real => $_) {
    // Word boundaries, not bare substring replacement. A two-letter username
    // such as "al" also occurs inside "always" and "Finally"; substring
    // substitution would quietly corrupt ordinary prose. Boundaries make
    // short names safe, while longest-first ordering protects "plex-meta"
    // from partial replacement by "plex". Names with non-word edges use
    // substring matching and require at least three characters.
    $cat = $s['cand'][$real] ?? null;
    $wordy = (bool)preg_match('/^\w[\s\S]*\w$|^\w$/u', $real);
    if ($wordy) {
      $pat = '/\b'.preg_quote($real, '/').'\b/iu';
      if (!preg_match($pat, $text)) continue;
      $pseudo = ($cat !== null) ? swm_mask_name($cat, $real) : swm_mask_lookup($real);
      if ($pseudo !== null) $text = preg_replace($pat, $pseudo, $text);
    } else {
      if (strlen($real) < 3 || stripos($text, $real) === false) continue;
      $pseudo = ($cat !== null) ? swm_mask_name($cat, $real) : swm_mask_lookup($real);
      if ($pseudo !== null) $text = str_ireplace($real, $pseudo, $text);
    }
  }
  return $text;
}
