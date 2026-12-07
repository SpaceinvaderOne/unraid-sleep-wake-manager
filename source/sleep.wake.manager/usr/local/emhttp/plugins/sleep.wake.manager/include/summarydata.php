<?PHP
/* The settings summary, as JSON. Read-only. */
$docroot = $docroot ?? $_SERVER['DOCUMENT_ROOT'] ?: '/usr/local/emhttp';
require_once "$docroot/webGui/include/Wrappers.php";
require_once __DIR__ . '/summary.php';
header('Content-Type: application/json');

$swm = 'sleep.wake.manager';
$cfg = parse_plugin_cfg($swm);
$defaults = @parse_ini_file("$docroot/plugins/$swm/default.cfg") ?: [];
$version = trim((string)@file_get_contents("$docroot/plugins/$swm/VERSION"));

/* Real names are opt-in, never the default: the whole reason this exists is
 * that its output gets pasted somewhere public. */
$keep = ($_REQUEST['names'] ?? '') === '1';

/* Whether masking has anything to do at all. Worked out by building masked
 * regardless of what was asked for, because with real names switched on the
 * legend is empty either way and the two cases are otherwise indistinguishable.
 *
 * Offer "include real names" only when the config contains names to mask,
 * such as listed containers, pools, hosts or processes. */
$probe    = swm_summary_build($cfg, $defaults, false);
$maskable = count($probe['legend']);
$built    = $keep ? swm_summary_build($cfg, $defaults, true) : $probe;

echo json_encode([
  'text'      => swm_summary_text($built, $version),
  'legend'    => $built['legend'],
  'unchanged' => $built['unchanged'],
  'names'     => $keep,
  'maskable'  => $maskable,
]);
