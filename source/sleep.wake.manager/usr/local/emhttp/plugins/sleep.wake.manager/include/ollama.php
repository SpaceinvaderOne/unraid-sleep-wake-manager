<?PHP
/* The Ollama assistant's server side: list models, and relay a chat.
 *
 * Everything stays on the user's own network - the browser talks to this
 * file, this file talks to the user's Ollama, and the diagnostic bundle goes
 * in UNMASKED because it never leaves the machine's trust boundary. That is
 * the entire privacy story, and it is why this is a separate endpoint from
 * the masked export rather than a mode of it.
 *
 * Three rules, enforced structurally:
 *   1. Advise only. This file has no path that writes configuration - it can
 *      only relay text - so the assistant cannot "apply" anything even if a
 *      model claims it did.
 *   2. Grounded. The system prompt is built HERE, fresh per request, from the
 *      live bundle. Any system message a client sends is discarded, so a
 *      crafted page cannot replace the grounding rules.
 *   3. Optional. Nothing else in the plugin references this file.
 *
 * POST-only: Unraid's platform prepend enforces CSRF on POST, same contract
 * as control.php. */

/* --- helpers, kept pure so the test suite can hold them down --------------- */

/* Only http(s), only somewhere plausible. This endpoint makes the server
 * fetch a URL the browser supplies, so the shape is pinned before anything
 * is fetched - not because an admin cannot be trusted with their own server,
 * but because a typo should fail loudly here rather than oddly later. */
function swm_ollama_valid_url($url) {
  $url = trim((string)$url);
  if ($url === '' || strlen($url) > 200) return false;
  if (!preg_match('#^https?://[A-Za-z0-9._\-\[\]]+(:[0-9]{1,5})?$#', rtrim($url, '/'))) return false;
  return rtrim($url, '/');
}

/* The conversation as the model will see it: the caller's turns, minus
 * anything that is not a plain user/assistant exchange. A system message
 * from the client is dropped - the grounding prompt is ours to write - and
 * the history is capped so an endless chat cannot grow past the context
 * window and silently push the system prompt out of it. */
function swm_ollama_clean_messages($json, $cap = 16) {
  $in = json_decode((string)$json, true);
  if (!is_array($in)) return [];
  $out = [];
  foreach ($in as $m) {
    $role = $m['role'] ?? '';
    $text = trim((string)($m['content'] ?? ''));
    if ($text === '' || !in_array($role, ['user', 'assistant'], true)) continue;
    $out[] = ['role' => $role, 'content' => $text];
  }
  return array_slice($out, -$cap);
}

/* The assistant's own grounding. Shorter than the frontier prompt - a local
 * model follows fewer instructions further - and advise-only is stated as
 * fact rather than requested as behaviour. */
function swm_ollama_system($bundleText) {
  return "You are the sleep assistant built into Sleep & Wake Manager, an Unraid plugin. "
       . "You run locally on the user's own server. You can only advise - you have no way "
       . "to change any setting; the user applies changes themselves in the Settings tab.\n\n"
       . "Rules:\n"
       . "- Only cite numbers that appear in the diagnostic data below. Never invent a figure.\n"
       . "- When suggesting a change, name the setting exactly as the data spells it, with a value.\n"
       . "- A schedule is the user's decision, not a fault. A refused suspend is a fault.\n"
       . "- If the data cannot answer something, say so.\n"
       . "- Be brief and concrete. One likely cause first.\n"
       . "- Plain prose. **bold** for setting names is fine; no other markdown - no headings, tables or links.\n\n"
       . "The live diagnostic data:\n\n" . $bundleText;
}

/* --- the endpoint ---------------------------------------------------------- */
if (($GLOBALS['SWM_OLLAMA_LIB'] ?? false) === true) return;

$docroot = $docroot ?? $_SERVER['DOCUMENT_ROOT'] ?: '/usr/local/emhttp';
require_once "$docroot/webGui/include/Wrappers.php";
require_once __DIR__ . '/collect.php';
header('Content-Type: application/json');

function swm_ollama_reply($arr) { echo json_encode($arr); exit; }

function swm_ollama_http($url, $post = null, $timeout = 8) {
  $ch = curl_init($url);
  curl_setopt_array($ch, [
    CURLOPT_RETURNTRANSFER => true,
    CURLOPT_CONNECTTIMEOUT => 5,
    CURLOPT_TIMEOUT => $timeout,
    CURLOPT_FOLLOWLOCATION => false,
  ]);
  if ($post !== null) {
    curl_setopt($ch, CURLOPT_POSTFIELDS, json_encode($post));
    curl_setopt($ch, CURLOPT_HTTPHEADER, ['Content-Type: application/json']);
  }
  $body = curl_exec($ch);
  $err  = curl_error($ch);
  curl_close($ch);
  if ($body === false) return [null, $err ?: 'no response'];
  $j = json_decode($body, true);
  return [$j, is_array($j) ? null : 'unparseable reply'];
}

$url = swm_ollama_valid_url($_POST['url'] ?? '');
if ($url === false) swm_ollama_reply(['ok' => false, 'error' => 'that does not look like an Ollama URL (expected http://host:11434)']);

switch ($_POST['action'] ?? '') {
  case 'tags':
    [$j, $err] = swm_ollama_http("$url/api/tags");
    if ($err !== null) swm_ollama_reply(['ok' => false, 'error' => "Ollama did not answer: $err"]);
    $models = [];
    foreach (($j['models'] ?? []) as $m) if (($m['name'] ?? '') !== '') $models[] = $m['name'];
    sort($models, SORT_NATURAL | SORT_FLAG_CASE);
    swm_ollama_reply(['ok' => true, 'models' => $models]);

  case 'chat':
    $model = trim((string)($_POST['model'] ?? ''));
    if ($model === '' || strlen($model) > 100) swm_ollama_reply(['ok' => false, 'error' => 'no model chosen']);
    $turns = swm_ollama_clean_messages($_POST['messages'] ?? '[]');
    if (!$turns) swm_ollama_reply(['ok' => false, 'error' => 'nothing to send']);

    // Fresh bundle every message: the countdown moves, checks change, and an
    // assistant reasoning over ten-minute-old state contradicts the page
    // beside it. Unmasked and promptless - the system prompt is composed here.
    $bundle = swm_export_build(swm_collect_bundle(7) + ['assistant' => true], true, false);
    $messages = array_merge([['role' => 'system', 'content' => swm_ollama_system($bundle['text'])]], $turns);

    // A local model on busy hardware legitimately takes minutes. PHP's own
    // execution limit has to be lifted or the reply dies at 30 seconds with
    // nothing to show for the tokens already generated.
    set_time_limit(360);
    [$j, $err] = swm_ollama_http("$url/api/chat", [
      'model' => $model,
      'messages' => $messages,
      'stream' => false,
      // num_ctx raised deliberately: several models default to 2048 tokens,
      // the bundle alone approaches that, and Ollama trims from the FRONT -
      // which silently deletes the system prompt and the grounding with it.
      'options' => ['num_ctx' => 8192, 'temperature' => 0.2],
    ], 300);
    if ($err !== null) swm_ollama_reply(['ok' => false, 'error' => "Ollama did not answer: $err"]);
    if (($j['error'] ?? '') !== '') swm_ollama_reply(['ok' => false, 'error' => (string)$j['error']]);
    $reply = trim((string)($j['message']['content'] ?? ''));
    if ($reply === '') swm_ollama_reply(['ok' => false, 'error' => 'the model returned an empty reply']);
    swm_ollama_reply(['ok' => true, 'reply' => $reply, 'model' => $model]);

  default:
    swm_ollama_reply(['ok' => false, 'error' => 'unknown action']);
}
