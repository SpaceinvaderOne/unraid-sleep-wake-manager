#!/bin/bash
# Structural guard on SleepWakeSettings.page's inline JS (no DOM/jQuery
# harness in this repo to run it for real - browseContainers already gets
# this right, so browseProcs is checked against the same expectation).
source "$(dirname "$0")/harness.sh"
PAGE="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/SleepWakeSettings.page"

# isolate one browse* method body: from its own "function(btn) {" line up to
# the next top-level "NAME: function(btn) {" (or the closing "};" of the
# SwmSettings object), so a match only counts if it is inside that method
extract() { # $1 = method name -> its body
  awk -v start="  $1: function" '
    $0 ~ start { found=1 }
    found { print; if ($0 ~ /^  [a-zA-Z]+: function\(btn\) \{$/ && $0 !~ start) exit }
  ' "$PAGE"
}

procs=$(extract browseProcs)
containers=$(extract browseContainers)

echo "$containers" | grep -q 'SwmSettings.touched()'
assert_rc 0 "browseContainers calls SwmSettings.touched() (the reference behaviour)" test $? -eq 0

echo "$procs" | grep -q 'SwmSettings.touched()'
assert_rc 0 "browseProcs calls SwmSettings.touched() so Apply enables after adding a process" test $? -eq 0

userscripts=$(extract browseUserScripts)
echo "$userscripts" | grep -q 'SwmSettings.touched()'
assert_rc 0 "browseUserScripts calls SwmSettings.touched() so Apply enables after picking a script" test $? -eq 0

# The Default button must always get past the window-conflict guard: it is
# the only way out of a conflicting cfg. That needs the page to know which
# submit button fired, and the guard to let Default through before it ever
# looks at winConflict.
grep -q "SwmSettings.submitBtn = this.name" "$PAGE"
assert_rc 0 "the page records which submit button was clicked" test $? -eq 0

conflictguard=$(awk '
  /Two windows that disagree/ { found=1 }
  found { print; if ($0 ~ /^  \}\);$/) exit }
' "$PAGE")
echo "$conflictguard" | grep -q "if (SwmSettings.submitBtn === '#default') return;"
assert_rc 0 "the conflict guard lets the Default button through before checking winConflict" test $? -eq 0

if command -v node >/dev/null 2>&1; then
  PAGE="$PAGE" node <<'JS'
const fs = require('fs');
const page = fs.readFileSync(process.env.PAGE, 'utf8');
const match = page.slice(page.indexOf('// Two windows that disagree')).match(/\$\(f\)\.on\('submit', function\(ev\) \{([\s\S]*?)\n  \}\);/);
if (!match) throw Error('submit handler missing');
const run = new Function('SwmSettings', 'swal', 'ev', match[1]);
for (const [button, invalid, conflict, blocked] of [
  ['apply', true, false, true], ['apply', false, true, true],
  ['apply', false, false, false], ['#default', true, true, false]
]) {
  let prevented = false, alerts = 0;
  run({submitBtn:button, winInvalid:invalid, winConflict:conflict},
      () => alerts++, {preventDefault(){prevented = true;}});
  if (prevented !== blocked || alerts !== Number(blocked)) throw Error('save guard mismatch');
}
if (!page.includes('onInvalid: function(bad) { SwmSettings.winInvalid = bad; }')) throw Error('invalid callback missing');
JS
  assert_eq 0 "$?" "actual submit guard blocks invalid/conflicting Apply but permits empty schedules and Default"
fi

# Nothing else in this suite ever parses the page's JavaScript. A syntax error
# in it renders perfectly well server-side and breaks the whole settings page in
# the browser, with every other test still green.
#
# The PHP has to come out first, and carefully: <?= ?> is an expression inside a
# JS statement so it becomes a literal, while <?if?> and <?foreach?> are whole
# control lines and have to go entirely.
if command -v node >/dev/null 2>&1; then
  for page in "$(dirname "$0")"/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/*.page; do
    name=$(basename "$page")
    # perl rather than a line-based pass: a <script>...</script> written on one
    # line would otherwise swallow the rest of the file. External <script src=>
    # tags carry no body and are skipped.
    js=$(perl -0777 -ne 'while (m{<script(?![^>]*\bsrc=)[^>]*>(.*?)</script>}gs) { print "$1\n;\n" }' "$page" \
      | perl -0777 -pe 's/<\?=.*?\?>/0/gs; s/^.*<\?(?:if|else|elseif|endif|foreach|endforeach|php|PHP).*$//gm; s/_\((.*?)\)_/$1/gs')
    [[ -n $(printf '%s' "$js" | tr -d '[:space:]') ]] || continue
    printf '%s\n' "$js" >"$TMP/$name.js"
    node --check "$TMP/$name.js" 2>"$TMP/$name.err"
    assert_rc 0 "$name: its inline JavaScript parses" test $? -eq 0
    [[ -s $TMP/$name.err ]] && head -3 "$TMP/$name.err" | sed 's/^/    /'
  done
else
  echo "  (node not found - JavaScript syntax not checked)"
fi

finish
