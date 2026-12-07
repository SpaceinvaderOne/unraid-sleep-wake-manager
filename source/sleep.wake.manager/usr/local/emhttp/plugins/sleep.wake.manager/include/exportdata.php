<?PHP
/* The export, as JSON: collect (include/collect.php), render (export.php),
 * report whether masking had anything to do. Read-only. */
$docroot = $docroot ?? $_SERVER['DOCUMENT_ROOT'] ?: '/usr/local/emhttp';
require_once "$docroot/webGui/include/Wrappers.php";
require_once __DIR__ . '/collect.php';
header('Content-Type: application/json');

$keep = ($_REQUEST['names'] ?? '') === '1';
$days = (int)($_REQUEST['days'] ?? 7);

$data = swm_collect_bundle($days);
$built = swm_export_build($data, $keep);

/* maskable mirrors summarydata.php: whether masking would do anything, worked
 * out from a masked build - with real names on, the legend is empty either
 * way, so the two cases are indistinguishable without one. */
$maskable = count($built['legend']);
if ($keep) $maskable = count(swm_export_build($data, false)['legend']);

echo json_encode([
  'text'     => $built['text'],
  'legend'   => $built['legend'],
  'maskable' => $maskable,
  'names'    => $keep,
  'days'     => $data['periodDays'],
]);
