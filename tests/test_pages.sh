#!/bin/bash
# Guards the webGUI page files against parse_text() pitfalls:
# ':name_help:' anchors emit a bare translate() call while ':end' always emits
# an orphaned '<?endif;?>' -> fatal "unexpected endif" at page eval. In-page
# help anchors MUST use the '_plug' suffix (which emits the matching '<?if').
source "$(dirname "$0")/harness.sh"
PLUG="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager"

for page in "$PLUG"/*.page; do
  name=$(basename "$page")
  bad=$(grep -c '^:.*_help:$' "$page")
  assert_eq 0 "$bad" "$name: no _help anchors (must be _plug)"
  plugs=$(grep -c '^:.*_plug:$' "$page")
  ends=$(grep -c '^:end$' "$page")
  assert_eq "$plugs" "$ends" "$name: every :end pairs with a _plug anchor"
  # Column-0 alternative-syntax loops get wrapped in <dt> by the Markdown pass
  # and can leave unbalanced HTML when their body is skipped at eval time.
  loops=$(grep -c '^<?foreach\|^<?endforeach' "$page")
  assert_eq 0 "$loops" "$name: no column-0 foreach blocks in page body"
  # every <?if must have a matching <?endif;?>: an unbalanced pair fatals the
  # whole page at eval time, which is silent until someone loads it
  ifs=$(grep -o '<?if ' "$page" | wc -l | tr -d ' ')
  ends=$(grep -o '<?endif;?>' "$page" | wc -l | tr -d ' ')
  assert_eq "$ifs" "$ends" "$name: <?if and <?endif;?> are balanced"
done
# The three pages must present as tabs, not stacked one under another. Unraid
# only tabs an xmenu when the user's global Display Setting says so, unless the
# container forces it. The plugin must remain tabbed regardless of that setting.
CONTAINER="$PLUG/SleepWake.page"
assert_eq 1 "$(grep -c '^Tabs="true"$' "$CONTAINER")" "the container forces tabbed layout"
assert_eq 1 "$(grep -c '^Type="xmenu"$' "$CONTAINER")" "the container is an xmenu"

# Each child needs a distinct Menu ordinal or the tab order is undefined and two
# tabs can collide.
ords=$(grep -h '^Menu="SleepWake:' "$PLUG"/SleepWake*.page | sort)
assert_eq 6 "$(echo "$ords" | wc -l | tr -d ' ')" "six child pages are registered as tabs"
assert_eq 6 "$(echo "$ords" | sort -u | wc -l | tr -d ' ')" "each child page has a distinct tab position"
# Status, then Report, then Settings. The report answers the question somebody
# arrives with - "why didn't it sleep" - so it sits next to the answer rather
# than behind the forty controls that caused it.
assert_eq 'Menu="SleepWake:2"' "$(head -1 "$PLUG/SleepWakeReport.page")" \
  "the report sits beside the status, not at the end"

# A key defined twice in the same JS object literal is not an error: the later
# one silently wins and the earlier is dead code.
# Scoped per object literal: a page may hold several Swm objects (the Report
# tab has SwmReport and SwmExport) and both legitimately define load() - only
# a repeat within ONE literal is the silent-shadowing bug.
for f in "$PLUG"/*.page; do
  name=$(basename "$f")
  dupes=$(awk '
    /^var Swm[A-Za-z]* = \{/ { obj=$2; delete seen; next }
    obj != "" && /^\};/ { obj="" }
    obj != "" && match($0, /^  [a-zA-Z_][a-zA-Z0-9_]*:/) {
      k = obj ":" substr($0, 3, RLENGTH - 3)
      if (k in seen) print k; seen[k] = 1
    }' "$f")
  assert_eq "" "$dupes" "$name: no key is defined twice in the same JS object"
done

# "0h 7m" reads as a finding when it means seven minutes. The formatter must
# drop units that are zero.
assert_eq 0 "$(grep -cE "^[[:space:]]*return h \+ 'h ' \+ m \+ 'm';[[:space:]]*$" "$PLUG/SleepWakeStatus.page")" \
  "the duration formatter does not emit a bare zero hours"

# Every section that can be collapsed must appear in the non-default map in the
# page's PHP, or its header will never say it holds something the user changed.
folded=$(grep -oE 'data-sect="[a-z]+" data-open="0"' "$PLUG/SleepWakeSettings.page" | grep -oE '"[a-z]+"' | head -20 | tr -d '"' | grep -v '^0$')
for sect in $folded; do
  assert_rc 0 "SleepWakeSettings.page: collapsed section '$sect' is in the non-default map" \
    grep -qE "'$sect' *=>" "$PLUG/SleepWakeSettings.page"
done

# A collapsed section must not be able to swallow the Apply and Done buttons.
assert_eq 1 "$(grep -c '<div class="swm-section-end">' "$PLUG/SleepWakeSettings.page")" \
  "there is a sentinel marking the end of the collapsible area"
assert_rc 0 "the sentinel comes before the Apply button" \
  test "$(grep -n '<div class="swm-section-end">' "$PLUG/SleepWakeSettings.page" | cut -d: -f1)" -lt \
       "$(grep -n 'name="#apply"' "$PLUG/SleepWakeSettings.page" | head -1 | cut -d: -f1)"

# A group marker must sit inside a value cell. As a block element between rows
# it would terminate the definition list, and every row below it would nest a
# level deeper and render misaligned.
bad=$(grep -nE '^[[:space:]]*<(div|p|h[1-6]|table|dl)[^>]*class="swm-g"' "$PLUG/SleepWakeSettings.page" | wc -l | tr -d ' ')
assert_eq 0 "$bad" "group markers are inline, never a block tag between rows"
assert_rc 0 "every group marker sits in a value cell" \
  test "$(grep -c '^: <span class="swm-g"' "$PLUG/SleepWakeSettings.page")" -eq \
       "$(grep -c 'class="swm-g"' "$PLUG/SleepWakeSettings.page")"

# Every section says what it holds, collapsed or not, so no capability is
# nameless. Media streaming in particular is easy to miss among ten rows.
for sect in mode sched jobs idle vms pre post energy adv; do
  assert_rc 0 "section '$sect' has a hint saying what is inside" \
    grep -q "data-sect=\"$sect\".*data-hint=" "$PLUG/SleepWakeSettings.page"
done

# Unraid hides inline help with CSS and toggles it from the Help button in the
# top bar. Showing every sibling when a section expands sets an inline style on
# those blockquotes and forces all the help open, overriding a preference that
# belongs to the whole webGUI.
assert_rc 0 "expanding a section does not force the inline help open" \
  grep -q "body.not('.inline_help')" "$PLUG/SleepWakeSettings.page"
assert_eq 0 "$(grep -c '^        body.toggle(o);' "$PLUG/SleepWakeSettings.page")" \
  "no blanket toggle of every sibling in a section"

# The "N set" badge means "you changed something here". vmPolicies is written by
# the page for every VM on the machine, so counting it would badge any server
# that merely has VMs.
assert_rc 1 "the VM badge ignores the auto-populated policy list" \
  grep -qE "'vms' *=> *\['vmMode', 'vmPolicies'\]" "$PLUG/SleepWakeSettings.page"

# A section long enough to read as a list must be broken into named groups, and
# its very first row has to start one, or the rows above the first divider look
# like strays. Short sections need no dividers at all.
ungrouped=$(awk '
  function flush() { if (rows >= 3 && !first) print sect; }
  /^<div class="swm-section"/ { flush(); sect=$0; rows=0; first=0; pend=0; next }
  /^_\(.*\)_:$/             { rows++; pend=1; next }
  /^: <span class="swm-g"/    { if (pend && rows == 1) first=1; pend=0; next }
  END { flush() }
' "$PLUG/SleepWakeSettings.page" | sed -E 's/.*data-sect="([a-z]+)".*/\1/')
assert_eq "" "$ungrouped" "every long section starts with a named group"

# Wake-on-LAN belongs in Advanced: it is how the machine can be woken at all, not
# a step in the pre-sleep sequence, and nobody should need to know the letters.
assert_rc 1 "there is no pre-sleep wake-on-LAN label" \
  grep -q "Set WOL options before sleep" "$PLUG/SleepWakeSettings.page"

# Unraid's own jobs are one subject with two opposite settings: one stops sleep
# while a job runs, the other wakes the machine before one is due. Keeping
# them together makes both settings visible for each maintenance task.
assert_rc 0 "the maintenance settings live in one section" \
  test "$(awk '/data-sect="jobs"/{f=1;next} /^<div class="swm-section"/{f=0} f&&/^_\(.*\)_:$/{n++} END{print n+0}' "$PLUG/SleepWakeSettings.page")" -eq 3

# The group name lives in the label cell. Without an equal-height spacer in the
# value cell, every grouped row renders its control higher than its label and
# the whole page reads as misaligned from the first group onward.
CSS="$PLUG/sleepwake.css"
assert_rc 0 "the value cell reserves the same height as the group name" \
  grep -q 'dd.swm-group::before { content: "\\00a0"; visibility: hidden; }' "$CSS"

# The section header ends in a rule of its own, so the first group in a section
# must not draw another one directly beneath it.
assert_rc 0 "the first group in a section does not double the header's rule" \
  grep -q 'dt.swm-group-first, dd.swm-group-first { border-top: none' "$CSS"
assert_rc 0 "and the page marks that group itself, since CSS cannot find it" \
  grep -q "addClass('swm-group-first')" "$PLUG/SleepWakeSettings.page"

# The Status page's actions live in the banner, not below the fold, and the
# inhibit buttons and the release button are two states of one control.
S="$PLUG/SleepWakeStatus.page"
assert_rc 0 "the action buttons sit inside the banner" \
  test "$(awk '/swm-banner-actions/,/^<\/div>$/' "$S" | grep -c 'type="button"')" -ge 5
assert_rc 0 "the release control starts hidden and swaps with the inhibit group" \
  grep -q 'id="swm-release-wrap" style="display:none"' "$S"
assert_eq 0 "$(grep -c 'swm-section' "$S")" "no leftover section headings on the Status page"

# Monitor is the observation-only mode. An unsupported dry-run setting must
# not appear as an available feature.
assert_eq 0 "$(grep -rc 'dryRun' "$PLUG" 2>/dev/null | grep -v ':0' | wc -l | tr -d ' ')" \
  "no dry-run setting survives anywhere in the payload"
assert_rc 0 "Monitor is offered as a mode, not buried in Advanced" \
  grep -q 'mk_option($cfg\[.service.\], "3"' "$PLUG/SleepWakeSettings.page"
assert_rc 0 "its period is revealed inline when chosen, not in a modal after Apply" \
  grep -q 'id="swm-monitor-days"' "$PLUG/SleepWakeSettings.page"

# Per-disk array exclusion. The safety argument rests entirely on the direction
# of the tick: the array defaults to fully watched, so the list has to name what
# is IGNORED. As an include-list a disk added to the array next year would
# arrive unmonitored and the server could suspend mid-write to it.
assert_rc 0 "the array row offers a middle answer, not just yes or no" \
  grep -q 'mk_option($cfg\[.checkArray.\], "some"' "$PLUG/SleepWakeSettings.page"
assert_rc 0 "the list is of disks to ignore, not disks to watch" \
  grep -q '_(Disks to ignore)_' "$PLUG/SleepWakeSettings.page"
assert_rc 0 "and says plainly what excluding one costs" \
  grep -q 'the server may suspend while one of them is being written to' "$PLUG/SleepWakeSettings.page"
assert_rc 0 "the exclusions post as their own field" \
  grep -q 'name="arrayExclude"' "$PLUG/SleepWakeSettings.page"
assert_rc 0 "with a default, so the section badge counts it like any other setting" \
  grep -q '^arrayExclude=' "$PLUG/default.cfg"
# The row only exists because of another row's answer, and expanding a section
# shows every row it holds - so the reveal has to re-run after that, or opening
# Idle conditions displays an exclusion list nobody asked for.
assert_rc 0 "choosing the middle answer reveals the list" \
  grep -q 'onchange="SwmSettings.reveals()"' "$PLUG/SleepWakeSettings.page"
assert_rc 0 "and expanding the section re-checks it rather than revealing it blindly" \
  grep -q 'SwmSettings.reveals();' "$PLUG/SleepWakeSettings.page"
# The advice this unlocks: name the disk and the exact setting, not the toggle.
assert_rc 0 "the status advice points at the new setting by name" \
  grep -q '_(Yes, except some disks)_' "$PLUG/SleepWakeStatus.page"

# Monitor runs the daemon and every check, so anything asking "is this set to
# run" must be told yes. A boolean cannot express all four modes, so the
# endpoint also names the mode explicitly.
assert_rc 0 "monitor counts as enabled" \
  grep -q "'enabled'=>in_array((string)(\$cfg\['service'\] ?? '0'), \['1','2','3'\], true)" "$PLUG/include/status.php"
assert_rc 0 "and the mode is stated outright, not left to be inferred" \
  grep -q "'mode'=>" "$PLUG/include/status.php"

# The network line lives inside each day row on the same midnight-anchored
# axis as the bands. A separately anchored chart can make a spike appear
# at midnight when it belongs to a different time.
assert_rc 1 "there is no separately-anchored network chart" \
  grep -q 'SwmReport.chart(d)' "$PLUG/SleepWakeReport.page"
assert_rc 0 "each day row can carry its own sparkline instead" \
  grep -q 'sparkline: function' "$PLUG/SleepWakeReport.page"
assert_rc 0 "on a log scale, so the limit line is visible next to big transfers" \
  grep -q 'Math.log' "$PLUG/SleepWakeReport.page"
assert_rc 0 "hours when sleep was not allowed have their own quiet colour" \
  grep -q "closed:   {label:\"_(Sleep not allowed)_\"" "$PLUG/SleepWakeReport.page"
assert_rc 0 "the page draws the server's day rows, not its own bands" \
  grep -q '(day.segs || \[\])' "$PLUG/SleepWakeReport.page"
assert_rc 1 "and does not re-derive anything from raw bands" \
  grep -q 'd.bands' "$PLUG/SleepWakeReport.page"
assert_rc 0 "the traffic line can be switched on and off" \
  grep -q '_(Show network traffic)_' "$PLUG/SleepWakeReport.page"

# Both pages load the same stylesheet, so a class name shared between two
# features risks a style collision. The Report day rows must not inherit
# display:flex from the Settings schedule widget's ".swm-strip" container.
assert_rc 1 "the report never uses the settings schedule-strip's container class" \
  grep -qF 'class="swm-strip">' "$PLUG/SleepWakeReport.page"
assert_eq 1 "$(grep -cE '^\.swm-strip\{' "$PLUG/sleepwake.css")" \
  "exactly one owner for the .swm-strip container class"

# Every check the daemon can raise must have a human name wherever checks are
# shown - a raw key like "pools" leaking onto a page reads as a bug.
for pg in SleepWakeStatus.page Sleep.php SleepWakeReport.page; do
  assert_rc 0 "the storage pools gate is named on $pg" \
    grep -q 'pools:"_(Storage pools)_"' "$PLUG/$pg"
done

# The settings summary: a button beside Default, and an overlay of its own
# rather than sweet-alert, which is sized for a sentence and a button.
assert_rc 0 "the summary is reachable from the button row" \
  grep -q 'value="_(Settings summary)_"' "$PLUG/SleepWakeSettings.page"
assert_rc 0 "real names are opt-in, never the default" \
  grep -q 'id="swm-sumnames"' "$PLUG/SleepWakeSettings.page"
# ...and offered only when masking did something. On a config listing no
# containers, pools, hosts or processes there is nothing to unmask, and the
# control would do nothing.
assert_rc 0 "the endpoint reports whether anything was maskable at all" \
  grep -q "'maskable'" "$PLUG/include/summarydata.php"
assert_rc 0 "and the opt-out is hidden when it would do nothing" \
  grep -q "swm-sumnameswrap').toggle" "$PLUG/SleepWakeSettings.page"
assert_rc 1 "the endpoint does not default to keeping names" \
  grep -q "names.*?? '1'" "$PLUG/include/summarydata.php"
# The legend is the key that undoes the masking. It belongs on screen and must
# never be inside the box that gets copied.
assert_rc 0 "the legend is rendered outside the copied text" \
  grep -q 'id="swm-sumlegend"' "$PLUG/SleepWakeSettings.page"
assert_rc 0 "and says so in as many words" \
  grep -q 'not copied' "$PLUG/SleepWakeSettings.page"
# navigator.clipboard needs a secure context and plenty of people reach this
# webGUI over plain http on a LAN address.
assert_rc 0 "copying works without https" \
  grep -q "execCommand('copy')" "$PLUG/SleepWakeSettings.page"

# The export: the diagnostic bundle handed to an AI model, from the Report tab.
assert_rc 0 "the export is reachable from the report" \
  grep -q 'value="_(Export for AI help)_"' "$PLUG/SleepWakeReport.page"
assert_rc 0 "it honours the period selected on the tab" \
  grep -q "days=' + SwmReport.days" "$PLUG/SleepWakeReport.page"
assert_rc 0 "the download is built from the preview box itself" \
  grep -q "new Blob(\[document.getElementById('swm-exptext').value\]" "$PLUG/SleepWakeReport.page"
assert_rc 0 "real names are an opt-out here too, hidden when maskless" \
  grep -q "swm-expnameswrap').toggle" "$PLUG/SleepWakeReport.page"
assert_rc 0 "the legend renders outside the exported text" \
  grep -q 'id="swm-explegend"' "$PLUG/SleepWakeReport.page"
assert_rc 0 "every exec in the collector is bounded" \
  bash -c '! grep -E "^  exec\(" "$PLUG/include/exportdata.php" | grep -v timeout'

# One floor calculation keeps the Status page, Report and export consistent.
# Nothing outside report.php may duplicate its arithmetic.
assert_eq 1 "$(grep -rl 'function swm_report_floor' "$PLUG" | wc -l | tr -d ' ')" \
  "the floor is computed in exactly one file"
assert_rc 1 "no page doubles a peak to invent a suggestion" \
  grep -qE 'peak \* 2|peak\*2' "$PLUG/SleepWakeStatus.page" "$PLUG/SleepWakeSettings.page"
assert_rc 1 "nothing reads the retired counter file" \
  grep -rq 'netfloor.csv' "$PLUG" --include='*.php' --include='*.page'

# The assistant (experimental): local, advise-only, optional.
assert_rc 0 "the assistant declares itself experimental on the page" \
  grep -q '_(EXPERIMENTAL)_' "$PLUG/SleepWakeAI.page"
assert_rc 0 "and says outright that nothing leaves the machine" \
  grep -q 'nothing leaves this machine' "$PLUG/SleepWakeAI.page"
assert_rc 0 "an unconfigured assistant explains the way in rather than a dead page" \
  grep -q 'swm-ai-setup' "$PLUG/SleepWakeAI.page"
# Escape-then-whitelist, in that order: the full reply is escaped first and
# only paired ** is re-introduced as bare <b> tags, so a model can emphasise
# a setting name but can never inject markup.
assert_rc 0 "replies are escaped before the one whitelisted substitution" \
  grep -q "SwmAI.esc(text).replace" "$PLUG/SleepWakeAI.page"
assert_rc 0 "optional means optional: the daemon never references ollama" \
  bash -c '! grep -qi ollama "$PLUG/scripts/sleepwake"'

finish
