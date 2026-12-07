#!/bin/bash
# Renders each .page through Unraid's own pipeline on a real server. php -l
# cannot see these failures at all: markdown mangling and an unbalanced <?if
# only bite at eval time, and the page then loads blank or badly laid out.
#
# Never rsync into the live plugin directory: the only test servers are live,
# running this plugin against the user's own settings, and armed to act when
# idle. The .page files are copied to a /tmp scratch path on the remote host
# instead and rendered from there, so a bad page under test can never replace
# what is actually deployed and in service.
source "$(dirname "$0")/harness.sh"
HOST=$SWM_TEST_HOST
PLUG="$(cd "$(dirname "$0")/.." && pwd)/source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager"

if [[ -z $HOST ]]; then
  echo "test_render.sh: skipped (set SWM_TEST_HOST to an Unraid server to run it)"
  exit 0
fi

if ! ssh -o BatchMode=yes -o ConnectTimeout=5 "root@$HOST" true 2>/dev/null; then
  echo "test_render.sh: skipped (no server at $HOST)"
  exit 0
fi

REMOTE_TMP="/tmp/swm-render-test.$$"
cleanup() { ssh -o BatchMode=yes -o ConnectTimeout=5 "root@$HOST" "rm -rf '$REMOTE_TMP'" >/dev/null 2>&1; }
trap cleanup EXIT

# The plugin's own pages resolve their assets/includes via "$docroot/plugins/
# sleep.wake.manager/...", and Unraid's core Translations.php resolves the
# Markdown parser and language files via that same $docroot - so it has to
# point somewhere that has both. Symlinking the real webGui/languages trees
# into the scratch dir (never the reverse) gets that without writing a single
# byte under the live plugin directory.
if ! ssh -o BatchMode=yes "root@$HOST" \
     "mkdir -p '$REMOTE_TMP/plugins/sleep.wake.manager' && ln -s /usr/local/emhttp/webGui '$REMOTE_TMP/webGui' && ln -s /usr/local/emhttp/languages '$REMOTE_TMP/languages'" 2>/dev/null; then
  echo "test_render.sh: skipped (could not create scratch dir on $HOST)"
  exit 0
fi
rsync -a "$PLUG/" "root@$HOST:$REMOTE_TMP/plugins/sleep.wake.manager/" >/dev/null

check_page() { # $1 = page file, $2.. = strings that must appear
  local page=$1; shift
  local out
  # display_errors is off in the server's CLI php.ini, so the parse and fatal
  # errors this test exists to catch would never reach us. Force it on.
  out=$(ssh -o BatchMode=yes "root@$HOST" "cd /usr/local/emhttp && php -d display_errors=1 -d error_reporting=E_ALL -r '
    \$docroot=\"$REMOTE_TMP\"; \$var=(array)@parse_ini_file(\"state/var.ini\"); \$disks=(array)@parse_ini_file(\"state/disks.ini\",true);
    require_once \"webGui/include/Wrappers.php\"; require_once \"webGui/include/Translations.php\"; require_once \"webGui/include/Helpers.php\";
    \$raw=file_get_contents(\"$REMOTE_TMP/plugins/sleep.wake.manager/$page\");
    \$body=preg_replace(\"/^.*?\n---\n/s\",\"\",\$raw);
    ob_start(); eval(\"?>\".Markdown(parse_text(\$body))); echo ob_get_clean();
  ' 2>&1")
  local needle
  for needle in "$@"; do
    case $out in
      *"$needle"*) PASS=$((PASS+1)) ;;
      *) FAIL=$((FAIL+1)); echo "  FAIL: $page did not render [$needle]" ;;
    esac
  done

  # Every settings row must sit at definition-list depth 1, and the page must
  # close every list it opens. A block-level tag at column 0 inside a row's
  # value nests every following row one level deeper. The page still renders
  # and every needle above still matches, but Unraid's "35% 1fr" grid is then
  # measured against the parent row instead of the page, so the whole rest of
  # the form is visibly misaligned.
  local depth
  # Script bodies are prose to the browser: a JS comment mentioning "<dl>" is
  # not a tag, and counting it would report a phantom unclosed list.
  depth=$(printf '%s' "$out" | awk '/<script/{s=1} !s{print} /<\/script>/{s=0}' | awk '
    { line = $0
      while (match(line, /<dl[^>]*>|<\/dl>|<dt>/)) {
        tok = substr(line, RSTART, RLENGTH)
        line = substr(line, RSTART + RLENGTH)
        if (tok ~ /^<dl/) d++
        else if (tok == "</dl>") d--
        else if (d != 1) bad++
      }
    }
    END { print (bad ? bad : 0) "," d+0 }')
  if [[ ${depth%,*} -ne 0 ]]; then
    FAIL=$((FAIL+1)); echo "  FAIL: $page has ${depth%,*} row(s) nested below the top-level list"
  else
    PASS=$((PASS+1))
  fi
  if [[ ${depth#*,} -ne 0 ]]; then
    FAIL=$((FAIL+1)); echo "  FAIL: $page ends with ${depth#*,} unclosed definition list(s)"
  else
    PASS=$((PASS+1))
  fi
  case $out in
    *"Parse error"*|*"Fatal error"*) FAIL=$((FAIL+1)); echo "  FAIL: $page produced a PHP error" ;;
    *) PASS=$((PASS+1)) ;;
  esac
}

check_page SleepWakeStatus.page   "Energy saved" "Recent activity" "Sleep now"
check_page SleepWakeSettings.page "Execute function" "Sleep allowed during" "Energy and cost" "Apply"
check_page SleepWakeReport.page   "Last 24 hours" "reading the trace"
check_page SleepWakeAI.page       "Sleep assistant" "EXPERIMENTAL"
check_page SleepWakeGuide.page    "How to wake this server" "If you have an NVIDIA card"
check_page SleepWakeAbout.page    "In memory of Ronald van den Berg" "GPL-2.0"
finish
