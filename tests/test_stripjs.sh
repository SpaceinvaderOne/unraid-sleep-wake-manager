#!/bin/bash
# Pure-function coverage for schedule-strip.js. Runs against the real file via
# Node's vm module (no reimplementation to drift out of sync). Node is a dev
# convenience, not a plugin runtime dependency, so this skips cleanly - rather
# than failing the whole suite - on a machine that does not have it.
source "$(dirname "$0")/harness.sh"
JS="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/schedule-strip.js"

if ! command -v node >/dev/null 2>&1; then
  echo "$(basename "$0"): SKIPPED (node not installed)"
  exit 0
fi

# Never nest "$(jseval "...")" directly inside another double-quoted string -
# bash 3.2 has been observed to misparse a brace/comma object literal in that
# position as brace expansion, silently splitting one argument into several.
# Always capture to a plain variable first, then reference that variable.
jseval() { # $1 = expression referencing S (the loaded SwmStrip); prints JSON
  node -e '
    var vm = require("vm"), fs = require("fs");
    var sandbox = {}; vm.createContext(sandbox);
    vm.runInContext(fs.readFileSync(process.argv[1], "utf8"), sandbox);
    var S = sandbox.SwmStrip;
    console.log(JSON.stringify(eval(process.argv[2])));
  ' "$JS" "$1"
}

# --- parseWindows: "." day separator, unambiguous by construction ---
got=$(jseval "S.parseWindows('23:00-07:00')")
assert_eq '[{"s":"23:00","e":"07:00","days":""}]' "$got" "plain window unchanged"

got=$(jseval "S.parseWindows('09:00-17:00@0.6')")
assert_eq '[{"s":"09:00","e":"17:00","days":"0.6"}]' "$got" "window with days"

got=$(jseval "S.parseWindows('07:00-08:00@1.2,20:00-21:00')")
assert_eq '[{"s":"07:00","e":"08:00","days":"1.2"},{"s":"20:00","e":"21:00","days":""}]' "$got" \
  "day-suffixed window immediately followed by another: unambiguous"

got=$(jseval "S.parseWindows('23:00-07:00@5.6')")
assert_eq '[{"s":"23:00","e":"07:00","days":"5.6"}]' "$got" "midnight-wrapping window with days"

# spaces around the "," separator must be stripped exactly like
# swm_normalize_csv does on the daemon side, or the two disagree about
# whether the same saved value allows sleep at all
got=$(jseval "S.parseWindows('09:00-17:00 , 18:00-19:00')")
assert_eq '[{"s":"09:00","e":"17:00","days":""},{"s":"18:00","e":"19:00","days":""}]' "$got" \
  "spaces around the separating comma are stripped, matching swm_normalize_csv"

got=$(jseval "S.parseWindows('')")
assert_eq '[]' "$got" "empty value"

# round-trip stability: parse -> serialize (same shape syncWins writes) -> parse again
serialize='function(wins){return wins.map(function(w){return w.s+"-"+w.e+(w.days?"@"+w.days:"")}).join(",")}'
for input in '23:00-07:00' '09:00-17:00@0.6' '23:00-07:00,09:00-17:00@0.6' '23:00-07:00@5.6' '' '07:00-08:00@1.2,20:00-21:00'; do
  s1=$(jseval "($serialize)(S.parseWindows('$input'))")
  s2=$(jseval "($serialize)(S.parseWindows($s1))")
  assert_eq "$s1" "$s2" "round-trip stable: $input"
done

# --- weeklySleepMinutes: day-restricted windows must not be projected onto days they don't apply to ---
got=$(jseval "S.weeklySleepMinutes(S.parseWindows('23:00-07:00'),0,'0,1,2,3,4,5,6')")
assert_eq '{"weekly":3360,"days":7}' "$got" "unrestricted 8h window counts on all 7 allowed days"

got=$(jseval "S.weeklySleepMinutes(S.parseWindows('09:00-17:00@0.6'),0,'0,1,2,3,4,5,6')")
assert_eq '{"weekly":960,"days":7}' "$got" "weekend-only 8h window counts on 2 days, not 7"

got=$(jseval "S.weeklySleepMinutes(S.parseWindows('09:00-17:00@0.6'),0,'1,2,3,4,5')")
assert_eq '{"weekly":0,"days":5}' "$got" "global sleepDays excludes the window's only listed days -> zero, never adds days back"

got=$(jseval "S.weeklySleepMinutes(S.parseWindows(''),0,'0,1,2,3,4,5,6')")
assert_eq '{"weekly":10080,"days":7}' "$got" "no windows configured -> full day on every allowed day"

got=$(jseval "S.weeklySleepMinutes(S.parseWindows('@x'),0,'0,1,2,3,4,5,6')")
assert_eq '{"weekly":0,"days":7}' "$got" \
  "a malformed (configured-but-unparseable) window list projects as zero sleep, not 24h - hadInput respected"

# --- addSegment: carry days through on agreement, refuse to absorb on conflict ---
got=$(jseval "S.addSegment(S.parseWindows('09:00-17:00@0.6'),17,18)")
assert_eq '[{"s":"09:00","e":"19:00","days":"0.6"}]' "$got" \
  "dragging an adjacent hour extends a day-restricted window and keeps its day list"

got=$(jseval "S.addSegment(S.parseWindows('09:00-12:00@1,12:00-15:00@2'),12,12)")
assert_eq '[{"s":"09:00","e":"12:00","days":"1"},{"s":"12:00","e":"15:00","days":"2"},{"s":"12:00","e":"13:00"}]' "$got" \
  "two touched windows with different day lists are left alone, not merged"

# --- parseWindows/cellsForList: a malformed suffix must not read as "always allowed" ---
got=$(jseval "S.parseWindows('').hadInput")
assert_eq 'false' "$got" "empty input has no suffix-parse-failure signal"

got=$(jseval "S.parseWindows('@x').hadInput")
assert_eq 'true' "$got" "malformed input is flagged even though it parses to nothing"

got=$(jseval "S.cellsForList(S.parseWindows('')).every(function(c){return c})")
assert_eq 'true' "$got" "no windows configured -> strip reads as always allowed"

got=$(jseval "S.cellsForList(S.parseWindows('@x')).some(function(c){return c})")
assert_eq 'false' "$got" "unparseable windows -> strip reads as none allowed, not always"

# whitespace-only input must still count as "nothing configured" (empty),
# not "configured but unparseable" - this depends on the .trim()
got=$(jseval "S.parseWindows(' ').hadInput")
assert_eq 'false' "$got" "whitespace-only input is empty input, not configured-but-unparseable"

# --- parseWindows: a doubled "@" must agree with the bash-side rule and fail closed ---
got=$(jseval "S.parseWindows('09:00-17:00@0.6@1')")
assert_eq '[]' "$got" "a doubled @ (0.6@1 is not a valid day list) drops the whole window, not just the trailing part"

got=$(jseval "S.parseWindows('09:00-17:00@0.6@1').hadInput")
assert_eq 'true' "$got" "doubled-@ input is still flagged as configured-but-unparseable, not empty"

# --- Apply must un-grey when a wake time is added or edited ---
# Unraid enables Apply from change events on VISIBLE controls, and the wake
# times live in a hidden field, so the strip has to say so itself via onChange.
# Without that, a user who added a wake time would have to toggle an unrelated
# setting to be able to save it. Driven through a DOM shim rather than checking
# the source text, so it tests behaviour and not spelling.
domtest() { # $1 = script body run after init, with `calls` counting onChange
  node -e '
    var vm = require("vm"), fs = require("fs");
    function El(tag) {
      this.tagName = tag; this.children = []; this.value = ""; this.style = {}; this.dataset = {};
      this.classList = { _s: {}, add: function(c){this._s[c]=1;}, remove: function(c){delete this._s[c];},
                         contains: function(c){return !!this._s[c];},
                         toggle: function(c,force){ var s=this._s; if(force===true){s[c]=1;} else if(force===false){delete s[c];} else { s[c]?delete s[c]:s[c]=1; } } };
      Object.defineProperty(this, "className", {
        get: function(){ return Object.keys(this.classList._s).join(" "); },
        set: function(v){ var s=this.classList._s={}; String(v).split(/\s+/).forEach(function(c){ if(c) s[c]=1; }); }
      });
      this._h = {};
    }
    El.prototype.appendChild = function(c){ this.children.push(c); c.parentNode = this;
      if (c.tagName === "option") (this.options = this.options || []).push(c);
      return c; };
    El.prototype.removeChild = function(c){ var i=this.children.indexOf(c); if(i>=0) this.children.splice(i,1); };
    El.prototype.remove = function(){ if (this.parentNode) this.parentNode.removeChild(this); };
    El.prototype.setAttribute = function(k,v){ this[k]=v; };
    El.prototype.addEventListener = function(e,f){ (this._h[e]=this._h[e]||[]).push(f); };
    El.prototype.fire = function(e){ (this._h[e]||[]).forEach(function(f){ f({preventDefault:function(){}}); }); };
    El.prototype._all = function(out){ out=out||[]; this.children.forEach(function(c){ out.push(c); c._all(out); }); return out; };
    El.prototype.querySelectorAll = function(sel){
      var cls = sel.replace(/^\./,"").split(/\s+/).pop().replace(/^\./,"");
      var r = this._all().filter(function(e){
        return e.classList.contains(cls) || String(e.className || "").split(/\s+/).indexOf(cls) >= 0;
      });
      r.forEach = Array.prototype.forEach; return r;
    };
    El.prototype.querySelector = function(sel){ return this.querySelectorAll(sel)[0] || null; };
    var document = { createElement: function(t){ return new El(t); }, createTextNode: function(){ return new El("#text"); },
                     addEventListener: function(){}, removeEventListener: function(){} };
    var sandbox = { document: document, window: { addEventListener: function(){}, removeEventListener: function(){} } };
    vm.createContext(sandbox);
    vm.runInContext(fs.readFileSync(process.argv[1], "utf8"), sandbox);
    var S = sandbox.SwmStrip;
    var mk = function(){ return new El("div"); };
    var o = { stripEl: mk(), daysContainer: mk(), wakeRows: mk(), winRows: mk(),
              wakeHidden: new El("input"), daysHidden: new El("input"), winsHidden: new El("input"),
              addBtn: new El("a"), addWinBtn: new El("a"), maxWakes: 4,
              winText: "window", winAllDaysText: "All allowed days", winPickDaysText: "Chosen days" };
    o.wakeHidden.value = "18:00=Evening"; o.daysHidden.value = "0,1,2,3,4,5,6"; o.winsHidden.value = "23:00-07:00";
    for (var d = 0; d < 7; d++) { var chip = mk(); chip.className = "swm-daychip"; o.daysContainer.appendChild(chip); }
    var calls = 0, conflict = false, invalid = false; o.onChange = function(){ calls++; };
    o.onInvalid = function(bad){ invalid = bad; };
    o.onConflict = function(bad){ conflict = bad; };
    if (process.argv[3]) eval(process.argv[3]);
    try { S.init(o); } catch (e) { console.log(JSON.stringify({error: String(e)})); process.exit(0); }
    var afterInit = calls;
    var out = eval(process.argv[2]);
    console.log(JSON.stringify(out));
  ' "$JS" "$1" "${2:-}"
}

got=$(domtest '({afterInit: afterInit})')
assert_eq '{"afterInit":0}' "$got" "building the rows from saved config does not claim unsaved changes"

got=$(domtest 'o.addBtn.fire("click"), ({calls: calls > 0})')
assert_eq '{"calls":true}' "$got" "adding a wake time enables Apply"

got=$(domtest 'var r = o.wakeRows.querySelectorAll(".swm-wake-row")[0]; var t = r.querySelector(".swm-wake-time"); t.value = "09:00"; t.fire("input"); ({calls: calls > 0})')
assert_eq '{"calls":true}' "$got" "editing a wake time enables Apply"

got=$(domtest 'var r = o.wakeRows.querySelectorAll(".swm-wake-row")[0]; var l = r.querySelector(".swm-wake-label"); l.value = "Morning"; l.fire("input"); ({calls: calls > 0, saved: o.wakeHidden.value})')
assert_eq '{"calls":true,"saved":"18:00=Morning"}' "$got" "typing a label enables Apply and is written to the hidden field without needing a blur"

got=$(domtest 'var r = o.wakeRows.querySelectorAll(".swm-wake-row")[0]; r.querySelector(".swm-wake-del").fire("click"); ({calls: calls > 0, saved: o.wakeHidden.value})')
assert_eq '{"calls":true,"saved":""}' "$got" "removing a wake time enables Apply"

# --- window options: action, idle, nowake -----------------------------------
got=$(jseval "S.parseWindows('23:00-06:00/shutdown/idle10@0.6')")
assert_eq '[{"s":"23:00","e":"06:00","days":"0.6","action":"shutdown","idle":"10"}]' "$got" "action and idle options are read"
got=$(jseval "S.parseWindows('23:00-06:00/nowake/shutdown')")
assert_eq '[{"s":"23:00","e":"06:00","days":"","action":"shutdown","nowake":true}]' "$got" "options in any order, nowake as a flag"
got=$(jseval "S.parseWindows('06:00-23:00,23:00-06:00/hibernate')")
assert_eq '[{"s":"06:00","e":"23:00","days":""}]' "$got" "an unknown option drops that window, matching the daemon"
got=$(jseval "S.parseWindows('23:00-06:00/idle0')"); assert_eq '[]' "$got" "idle out of range drops the window"
got=$(jseval "S.parseWindows('23:00-06:00/sleep/shutdown')"); assert_eq '[]' "$got" "a duplicate action drops the window"
got=$(jseval "S.parseWindows('23:00-06:00/idle007')"); assert_eq '[{"s":"23:00","e":"06:00","days":"","idle":"7"}]' "$got" "idle is base 10"
got=$(jseval "S.windowToken({s:'23:00',e:'06:00',days:'0.6',action:'shutdown',idle:'10',nowake:true})")
assert_eq '"23:00-06:00/shutdown/idle10/nowake@0.6"' "$got" "serialised in canonical order, days last"

# shared grammar corpus - keep in step with the other two suites
for idle in 18446744073709551617 18446744073709553056 00000000000000000000001441; do
  got=$(jseval "S.parseWindows('23:00-06:00/idle$idle').length")
  assert_eq 0 "$got" "corpus: out-of-range idle $idle rejected"
done
got=$(jseval "S.parseWindows('23:00-06:00/idle00000000000000000000001440')[0].idle")
assert_eq '"1440"' "$got" "corpus: padded idle 1440 accepted and normalised"
got=$(jseval "S.parseWindows('23:00-06:00/shutdown/idle10@0.6').length"); assert_eq 1 "$got" "corpus: full grammar accepted"
got=$(jseval "S.parseWindows('06:00-23:00').length"); assert_eq 1 "$got" "corpus: a plain window accepted"
got=$(jseval "S.parseWindows('23:00-06:00/sleep/').length"); assert_eq 0 "$got" "corpus: a trailing slash after an option is unparseable"
got=$(jseval "S.parseWindows('23:00-06:00/').length"); assert_eq 0 "$got" "corpus: a bare trailing slash is unparseable"
got=$(jseval "S.parseWindows('23:00-06:00//sleep').length"); assert_eq 0 "$got" "corpus: a doubled slash is unparseable"
got=$(jseval "S.parseWindows('23:00-06:00/hibernate').length"); assert_eq 0 "$got" "corpus: an unknown option is unparseable"
got=$(jseval "S.parseWindows('23:00-06:00/idle0').length"); assert_eq 0 "$got" "corpus: idle 0 is out of range"
for input in '23:00-06:00/shutdown/idle10@0.6' '06:00-23:00/idle15,23:00-06:00/shutdown/nowake'; do
  s1=$(jseval "S.parseWindows('$input').map(S.windowToken).join(',')")
  s2=$(jseval "S.parseWindows($s1).map(S.windowToken).join(',')")
  assert_eq "$s1" "$s2" "round-trip stable with options: $input"
done
got=$(jseval "S.conflicts(S.parseWindows('22:00-06:00,23:00-06:00/shutdown'),'sleep').length"); assert_eq 1 "$got" "overlap with different actions is a conflict"
got=$(jseval "S.conflicts(S.parseWindows('22:00-06:00/sleep,23:00-06:00'),'sleep').length"); assert_eq 0 "$got" "explicit sleep over default sleep is not"
got=$(jseval "S.conflicts(S.parseWindows('22:00-06:00,23:00-06:00/shutdown'),'shutdown').length"); assert_eq 0 "$got" "nor is default shutdown over explicit shutdown"
got=$(jseval "S.conflicts(S.parseWindows('22:00-06:00@1.2,23:00-06:00/shutdown@5.6'),'sleep').length"); assert_eq 0 "$got" "windows on different days never conflict"
got=$(jseval "S.conflicts(S.parseWindows('06:00-23:00,23:00-06:00/shutdown'),'sleep').length"); assert_eq 0 "$got" "windows that meet do not overlap"
got=$(jseval "S.cellActions(S.parseWindows('06:00-23:00,23:00-06:00/shutdown'),'sleep')[23]"); assert_eq '"shutdown"' "$got" "the 23:00 cell is a shutdown cell"
got=$(jseval "S.cellActions(S.parseWindows('06:00-23:00,23:00-06:00/shutdown'),'sleep')[12]"); assert_eq '"sleep"' "$got" "the noon cell sleeps"
got=$(jseval "S.cellActions(S.parseWindows('22:00-06:00,23:00-06:00/shutdown'),'sleep')[23]"); assert_eq '"mixed"' "$got" "a conflicting hour is marked mixed"
got=$(jseval "S.warnings(S.parseWindows('06:00-22:00,23:00-06:00/shutdown'),{defaultAction:'sleep'})"); assert_eq '["gap"]' "$got" "a shutdown window no window ends at warns of the gap"
got=$(jseval "S.warnings(S.parseWindows('06:00-23:00,23:00-06:00/shutdown'),{defaultAction:'sleep',maxSleepHours:24,tasksTicked:true})"); assert_eq '["tasks","safety"]' "$got" "tasks and the safety net warn when a shutdown window exists"
got=$(jseval "S.warnings(S.parseWindows('06:00-23:00'),{defaultAction:'sleep',maxSleepHours:24,tasksTicked:true})"); assert_eq '[]' "$got" "no shutdown window, no warnings"
got=$(jseval "S.warnings(S.parseWindows('23:00-06:00'),{defaultAction:'shutdown'})"); assert_eq '[]' "$got" "pure shutdown mode has nothing to wake from, so no gap warning"
got=$(jseval "S.warnings(S.parseWindows('06:00-22:00,23:00-06:00/shutdown/nowake'),{defaultAction:'sleep'})"); assert_eq '[]' "$got" "a nowake window is not woken for, so no gap warning either"
got=$(jseval "S.weeklySleepMinutes(S.parseWindows('00:00-10:00/idle60'),30,'0').weekly"); assert_eq 540 "$got" "a window's own idle is what the projection subtracts"

got=$(jseval "S.addSegment(S.parseWindows('22:00-23:00/shutdown/idle10,23:00-00:00/shutdown/idle20'),22,23).map(S.windowToken).sort().join('|')")
assert_eq '"22:00-00:00/shutdown|22:00-23:00/shutdown/idle10|23:00-00:00/shutdown/idle20"' "$got" "a drag across two windows that differ only in idle keeps their action, so nothing conflicts"
got=$(jseval "S.conflicts(S.addSegment(S.parseWindows('22:00-23:00/shutdown/idle10,23:00-00:00/shutdown/idle20'),22,23),'sleep').length")
assert_eq 0 "$got" "and the result saves"

# --- conflicts use a weekly timeline and permitted START days ---
for spec in \
  '23:00-06:00/sleep@5,01:00-04:00/shutdown@6|0,1,2,3,4,5,6|[[0,1]]|Friday tail overlaps Saturday morning' \
  '23:00-06:00/sleep@5,01:00-04:00/shutdown@5|0,1,2,3,4,5,6|[]|Friday morning is not Friday night' \
  '23:00-06:00/sleep@6,01:00-04:00/shutdown@0|6,0|[[0,1]]|Saturday tail wraps into Sunday' \
  '23:00-06:00/sleep@0,01:00-04:00/shutdown@0|0|[]|Sunday morning is not Sunday night' \
  '23:00-06:00/sleep@5,01:00-04:00/shutdown@6|5|[]|Saturday start excluded globally' \
  '23:00-06:00/sleep@5,01:00-04:00/shutdown@6|6|[]|Friday start excluded globally' \
  '23:00-06:00/sleep@5,22:00-04:00/shutdown@5|5|[[0,1]]|permitted Friday overnight windows conflict' \
  '23:00-06:00/sleep@5,23:00-04:00/shutdown@5||[]|no globally permitted starts means no conflict' \
  '09:00-12:00/sleep@1,10:00-11:00/shutdown@1|2|[]|global days also exclude daytime windows' \
  '23:00-06:00/sleep@5,06:00-07:00/shutdown@6|5,6|[]|overnight end is exclusive' \
  '23:00-06:01/sleep@5,06:00-07:00/shutdown@6|5,6|[[0,1]]|one minute overnight overlap counts' \
  '23:00-06:00/sleep@5,01:00-04:00/sleep@6|5,6|[]|same action overnight overlap is allowed' \
  '06:00-06:00/sleep@5,05:00-07:00/shutdown@5|5|[]|equal endpoints cover no minutes' \
  '23:00-06:00,01:00-04:00/shutdown|5,6|[[0,1]]|unsuffixed windows use global start days' \
  '23:00-06:00,01:00-04:00/shutdown|5|[]|unsuffixed morning starts only on permitted day' \
  '23:00-06:00/sleep@5,22:00-04:00/shutdown@4|4,5|[]|adjacent overnight starts need not overlap'; do
  IFS='|' read -r windows days expected label <<< "$spec"
  got=$(jseval "S.conflicts(S.parseWindows('$windows'),'sleep','$days')")
  assert_eq "$expected" "$got" "$label"
done
got=$(domtest '({conflict:conflict,calls:calls,marks:o.winRows.querySelectorAll(".swm-win-conflict").length})' 'o.winsHidden.value="23:00-06:00/sleep@5,01:00-04:00/shutdown@6";')
assert_eq '{"conflict":true,"calls":0,"marks":2}' "$got" "saved overnight conflict marks both rows without dirtying form"
got=$(domtest 'var ch=o.daysContainer.children[6]; ch.fire("click"); var off=[conflict,o.winRows.querySelectorAll(".swm-win-conflict").length,o.daysHidden.value,calls]; ch.fire("click"); ({off:off,on:[conflict,o.winRows.querySelectorAll(".swm-win-conflict").length,calls]})' 'o.winsHidden.value="23:00-06:00/sleep@5,01:00-04:00/shutdown@6";')
assert_eq '{"off":[false,0,"0,1,2,3,4,5",1],"on":[true,2,2]}' "$got" "global day toggles clear and restore conflict marks and callback"
got=$(domtest '({conflict:conflict,calls:calls})' 'o.winsHidden.value="09:00-12:00/sleep@6,10:00-11:00/shutdown@6"; o.daysHidden.value="5";')
assert_eq '{"conflict":false,"calls":0}' "$got" "initial conflict validation honours saved global days"

# Invalid rows remain explicit until corrected or deliberately removed.
got=$(domtest '({saved:o.winsHidden.value,invalid:invalid,calls:calls,rows:o.winRows.querySelectorAll(".swm-win-raw").length})' 'o.winsHidden.value="23:00-06:00/hibernate";')
assert_eq '{"saved":"23:00-06:00/hibernate","invalid":true,"calls":0,"rows":1}' "$got" "unparsed saved token remains visible and cannot become unrestricted"
got=$(domtest '({saved:o.winsHidden.value,invalid:invalid,calls:calls})' 'o.winsHidden.value="06:00-06:00";')
assert_eq '{"saved":"06:00-06:00","invalid":true,"calls":0}' "$got" "equal endpoints retain their zero-coverage token and block Apply"
got=$(domtest 'var r=o.winRows.querySelectorAll(".swm-win-row")[0]; var e=r.querySelector(".swm-win-e"); e.value="23:00"; e.fire("change"); ({saved:o.winsHidden.value,invalid:invalid})')
assert_eq '{"saved":"23:00-23:00","invalid":true}' "$got" "edited equal endpoints cannot clear the schedule"
for field in swm-win-s swm-win-idle; do
  got=$(domtest "var r=o.winRows.querySelectorAll('.swm-win-row')[0]; var e=r.querySelector('.$field'); e.value='$([[ $field == swm-win-idle ]] && echo 0)'; e.fire('change'); ({saved:o.winsHidden.value,invalid:invalid})")
  assert_eq '{"saved":"invalid","invalid":true}' "$got" "incomplete or invalid $field is rejected even without an Apply guard"
done
got=$(domtest 'var r=o.winRows.querySelectorAll(".swm-win-row")[0]; var e=r.querySelector(".swm-win-raw"); e.value="23:00-06:00/shutdown@5"; e.fire("input"); ({saved:o.winsHidden.value,invalid:invalid})' 'o.winsHidden.value="23:00-06:00/hibernate@5";')
assert_eq '{"saved":"23:00-06:00/shutdown@5","invalid":false}' "$got" "raw token can be explicitly corrected with days and action intact"
got=$(domtest 'o.winRows.querySelectorAll(".swm-win-row")[0].querySelector(".swm-win-del").fire("click"); ({saved:o.winsHidden.value,invalid:invalid})' 'o.winsHidden.value="bad";')
assert_eq '{"saved":"","invalid":false}' "$got" "deliberately deleting the last invalid row allows an empty schedule"
got=$(domtest 'o.addWinBtn.fire("click"); ({saved:o.winsHidden.value,invalid:invalid})' 'o.winsHidden.value="";')
assert_eq '{"saved":"invalid","invalid":true}' "$got" "new incomplete row must be completed or removed"
got=$(domtest '({saved:o.winsHidden.value,invalid:invalid})' 'o.winsHidden.value="09:00-10:00,bad";')
assert_eq '{"saved":"09:00-10:00,bad","invalid":true}' "$got" "invalid token in a mixed list is not dropped"
got=$(domtest 'var e=o.winRows.querySelector(".swm-win-raw"); e.value="   "; e.fire("input"); ({saved:o.winsHidden.value,invalid:invalid})' 'o.winsHidden.value="bad";')
assert_eq '{"saved":"invalid","invalid":true}' "$got" "clearing raw text is not deletion"

# Submit the actual hidden value through the normaliser, not a reconstructed token.
if command -v php >/dev/null 2>&1; then
  UPDATE="$(dirname "$JS")/include/update.sleepwake.php"
  for initial in '23:00-06:00/hibernate' 'bad,09:00-10:00'; do
    hidden=$(domtest 'o.winsHidden.value' "o.winsHidden.value='$initial';")
    got=$(php -r '$_POST=["sleepWindows"=>json_decode($argv[2]),"#command"=>"restart"]; $save=true; require $argv[1]; echo !$save && !isset($_POST["#command"]) ? "rejected" : "saved";' "$UPDATE" "$hidden")
    assert_eq rejected "$got" "DOM hidden invalid schedule is rejected by PHP: $initial"
  done
fi

finish
