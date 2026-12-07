<?PHP
/* The array slots that can be excluded from the idle check, and enough about
 * each one to pick the right row without guessing.
 *
 * Read-only, and deliberately cheap: everything except the share list comes
 * from disks.ini, which Unraid keeps in memory.
 */

/* Returns slot name => [id, spun, size, shares, label], in disks.ini order. */
function swm_array_disks($ini = '/var/local/emhttp/disks.ini', $mnt = '/mnt') {
  $out = [];
  $name = ''; $dev = ''; $id = ''; $spun = false; $size = 0.0;
  foreach (@file($ini) ?: [] as $line) {
    if (preg_match('/^name="(.*)"/', $line, $m)) { $name = $m[1]; $dev = $id = ''; $spun = false; $size = 0.0; }
    elseif (preg_match('/^device="(.*)"/', $line, $m)) $dev = $m[1];
    elseif (preg_match('/^id="(.*)"/', $line, $m)) $id = $m[1];
    elseif (preg_match('/^spundown="1"/', $line)) $spun = true;
    elseif (preg_match('/^size="([0-9]+)"/', $line, $m)) $size = (float)$m[1] * 1024;   // disks.ini counts 1 KB blocks
    // An empty device is a slot with no disk in it: a parity drive that was
    // never fitted, or one that has been removed. Offering those as exclusions
    // would be offering to ignore nothing.
    elseif (preg_match('/^type="(Parity|Data)"/', $line) && $name !== '' && $dev !== '')
      $out[$name] = ['id' => $id, 'spun' => $spun, 'size' => $size];
  }

  foreach ($out as $slot => &$d) {
    // Size is free and always available, and it is what tells two otherwise
    // identical rows apart when the shares cannot be read.
    $b = $d['size'];
    $d['label'] = $b >= 1e12 ? round($b / 1e12, $b >= 1e13 ? 0 : 1).' TB'
                : ($b > 0 ? round($b / 1e9).' GB' : '');
    $d['shares'] = [];
    // Which shares live on the slot answers the actual question somebody has
    // here - "which one is appdata on?" - but only ask it of a disk that is
    // already spinning. Listing a spun-down disk's root directory wakes it, and
    // a settings page that spins up the whole array just by being opened is a
    // worse bug than a missing hint.
    if ($d['spun'] || !is_dir("$mnt/$slot")) continue;
    foreach (@scandir("$mnt/$slot") ?: [] as $ent) {
      if ($ent === '' || $ent[0] === '.' || !is_dir("$mnt/$slot/$ent")) continue;
      $d['shares'][] = $ent;
    }
    sort($d['shares'], SORT_NATURAL | SORT_FLAG_CASE);
    if ($d['shares']) {
      $names = htmlspecialchars(implode(', ', $d['shares']));
      $d['label'] = $d['label'] === '' ? $names : $d['label'].' &middot; '.$names;
    }
  }
  unset($d);
  return $out;
}
