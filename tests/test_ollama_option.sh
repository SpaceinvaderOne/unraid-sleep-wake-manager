#!/bin/bash
# Execute the saved option's actual page expression with Unraid's raw-output
# mk_option contract, then parse its HTML rather than matching escaped strings.
source "$(dirname "$0")/harness.sh"
PLUG="$(cd "$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager" && pwd)"
if ! command -v php >/dev/null 2>&1; then
  echo "$(basename "$0"): SKIPPED (php not installed)"
  exit 0
fi
export PLUG
cat >"$TMP/option.php" <<'PHP'
<?php
$page = file_get_contents(getenv('PLUG').'/SleepWakeSettings.page');
if (!preg_match('/<select name="ollamaModel"[^>]*>(.*?)<\/select>/s', $page, $m)) exit(1);
$template = str_replace('<?if', '<?php if', str_replace('<?endif;', '<?php endif;', $m[1]));
function mk_option($selected, $value, $text) {
  return '<option value="'.$value.'"'.($selected === $value ? ' selected' : '').'>'.$text.'</option>';
}
$hasDom = class_exists('DOMDocument');
$cases = [
  'registry.example/team/model:tag',
  '\'"></option><script>alert("x")</script><option value="other" onmouseover="bad">& model',
  'model" autofocus onfocus="bad',
  'model<&\'"é',
  "bad\xFFutf8"
];
foreach ($cases as $model) {
  $cfg = ['ollamaModel'=>$model];
  ob_start(); eval('?>'.$template); $html = ob_get_clean();
  if (!$hasDom) continue; // Still evaluate every case to catch template errors.
  $doc = new DOMDocument();
  libxml_use_internal_errors(true);
  $doc->loadHTML('<?xml encoding="UTF-8"><select>'.$html.'</select>');
  $options = $doc->getElementsByTagName('option');
  if ($options->length !== 1 || $doc->getElementsByTagName('script')->length !== 0) exit(2);
  $option = $options->item(0);
  $expected = htmlspecialchars_decode(htmlspecialchars($model, ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8'), ENT_QUOTES);
  if ($option->getAttribute('value') !== $expected || $option->textContent !== $expected) exit(3);
  if (!$option->hasAttribute('selected') || $option->attributes->length !== 2) exit(4);
}
// No saved choice means no invented option.
$cfg = ['ollamaModel'=>''];
ob_start(); eval('?>'.$template); $html = ob_get_clean();
if (trim($html) !== '') exit(5);
echo $hasDom ? 'ok' : 'no-dom';
PHP
out=$(php "$TMP/option.php")
rc=$?
assert_eq 0 "$rc" "saved model template evaluates for all inputs"
if [[ $rc -eq 0 && $out == no-dom ]]; then
  echo 'Saved model DOM checks: SKIPPED (PHP DOM extension not installed)'
else
  assert_eq ok "$out" "one selected literal option preserves quotes, markup and Unicode without injection"
fi
finish
