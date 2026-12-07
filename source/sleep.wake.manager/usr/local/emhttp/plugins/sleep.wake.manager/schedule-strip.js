/* Sleep windows strip + day chips + wake times. Vanilla JS, no deps.
 * Windows model: csv list "HH:MM-HH:MM,..." in a hidden input; empty = always
 * allowed. Each drag on the strip adds a segment, merging with any window it
 * overlaps or touches (including across midnight); painting the whole day
 * clears the list back to "always". Windows are also editable as rows. */
var SwmStrip = (function() {
  function pad(n) { return (n < 10 ? '0' : '') + n; }
  function hm(str) {
    var m = /^(\d{1,2}):(\d{2})$/.exec(str || '');
    if (!m) return null;
    var h = +m[1], mi = +m[2];
    if (h > 23 || mi > 59) return null;
    return { h: h, m: mi };
  }
  var OPT_RE = /^(sleep|shutdown|nowake|idle\d+)$/;
  function parseWindows(csv) {
    // A window's day list uses "." ("@0.6"), not ",", specifically so it can
    // never collide with the "," that separates windows in the list - so a
    // plain split is unambiguous and correct, no token-scanning needed.
    // Mirrors swm_normalize_csv exactly: without this, "09:00-17:00 , 18:00-19:00"
    // (spaces around the separating comma - trim() alone only strips the ends)
    // splits into " 18:00-19:00" and "09:00-17:00 ", both of which fail hm()'s
    // anchored match, so the daemon sleeps but the strip says no sleep is possible.
    var raw = String(csv || '').trim().replace(/\s*,\s*/g, ','), out = [];
    raw.split(',').forEach(function(w) {
      if (!w) return;
      var days = '', at = w.indexOf('@');
      // Split on the FIRST "@" only, matching the bash-side rule exactly. A
      // leftover second "@" ("0.6@1") is not a day list at all, so the whole
      // window is unparseable and must be dropped, not partially honoured.
      if (at >= 0) {
        days = w.slice(at + 1);
        w = w.slice(0, at);
        if (!/^[0-6](\.[0-6])*$/.test(days)) return;
      }
      // Options follow the time range, slash-separated, any order, each at
      // most once - the grammar of swm_window_parse in the daemon. Anything
      // it would not accept is dropped here too, so the strip never shows a
      // window the daemon is going to skip. Keys are only added when set, so
      // a plain window is just {s, e, days}.
      var parts = w.split('/'), range = parts.shift();
      var action = '', idle = '', nowake = false, bad = false;
      parts.forEach(function(o) {
        if (!OPT_RE.test(o)) { bad = true; return; }
        if (o === 'sleep' || o === 'shutdown') { if (action) bad = true; action = o; }
        else if (o === 'nowake') { if (nowake) bad = true; nowake = true; }
        else {
          if (idle !== '') bad = true;
          var n = parseInt(o.slice(4), 10);
          if (n < 1 || n > 1440) bad = true;
          idle = String(n);
        }
      });
      if (bad) return;
      var p = range.split('-');
      if (p.length !== 2 || !hm(p[0]) || !hm(p[1])) return;
      var win = { s: p[0], e: p[1], days: days };
      if (action) win.action = action;
      if (idle) win.idle = idle;
      if (nowake) win.nowake = true;
      out.push(win);
    });
    // Lets a caller tell "nothing configured" (always allowed) apart from
    // "configured but every entry was unparseable" (the strip must not then
    // paint itself fully green, which would say the opposite of what the
    // daemon actually does with an unparseable window: it fails closed).
    out.hadInput = raw !== '';
    return out;
  }
  function windowToken(w) {
    // The one serialiser. Canonical order: range, action, idle, nowake, days.
    return w.s + '-' + w.e + (w.action ? '/' + w.action : '') + (w.idle ? '/idle' + w.idle : '') +
           (w.nowake ? '/nowake' : '') + (w.days ? '@' + w.days : '');
  }
  function effectiveAction(w, defaultAction) { return w.action || defaultAction || 'sleep'; }
  function conflicts(wins, defaultAction, sleepDaysCsv) {
    // Both day lists apply to the START day, as in swm_window_now. Overnight
    // minutes belong to the following calendar day, including Saturday -> Sunday.
    // Omitted global days means all days; an explicitly empty list means none.
    var days = String(sleepDaysCsv === undefined ? '0,1,2,3,4,5,6' : sleepDaysCsv).split(',');
    var masks = wins.map(function(w) {
      var mask = [], start = hm(w.s), length = windowMinutes(w);
      if (!start || !length) return mask;
      for (var day = 0; day < 7; day++) {
        if (days.indexOf(String(day)) < 0 || (w.days && w.days.split('.').indexOf(String(day)) < 0)) continue;
        var from = day * 1440 + start.h * 60 + start.m;
        for (var m = 0; m < length; m++) mask[(from + m) % 10080] = true;
      }
      return mask;
    });
    // Pairs of windows that cover a common minute with different actions.
    // The daemon opens nothing there; the page refuses to save it.
    var out = [], i, j, k;
    for (i = 0; i < wins.length; i++) for (j = i + 1; j < wins.length; j++) {
      if (effectiveAction(wins[i], defaultAction) === effectiveAction(wins[j], defaultAction)) continue;
      for (k = 0; k < 10080; k++) if (masks[i][k] && masks[j][k]) { out.push([i, j]); break; }
    }
    return out;
  }
  function cellActions(wins, defaultAction) {
    var acts = [], i;
    for (i = 0; i < 24; i++) acts.push('');
    wins.forEach(function(w) {
      var c = winCells(w.s, w.e), a = effectiveAction(w, defaultAction);
      for (var j = 0; j < 24; j++) if (c[j]) acts[j] = (!acts[j] || acts[j] === a) ? a : 'mixed';
    });
    return acts;
  }
  function warnings(wins, o) {
    // Things worth saying about a schedule with a shutdown window in it.
    // Codes, not sentences: the page owns the words and their translation.
    o = o || {};
    var out = [];
    var shut = wins.filter(function(w) { return effectiveAction(w, o.defaultAction) === 'shutdown'; });
    if (!shut.length) return out;
    var hasSleep = wins.some(function(w) { return effectiveAction(w, o.defaultAction) === 'sleep'; });
    var ends = {};
    wins.forEach(function(w) { ends[w.e] = true; });
    // gap: a shutdown window the server would be woken for, that no window
    // runs up to - so the countdown is frozen until it opens, and the
    // shutdown lands an idle-time late
    if (hasSleep && shut.some(function(w) { return !w.nowake && !ends[w.s]; })) out.push('gap');
    if (o.tasksTicked) out.push('tasks');
    if (o.maxSleepHours > 0) out.push('safety');
    return out;
  }
  function winCells(s, e) { // 24 bools for one window; start==end -> none
    var S = hm(s), E = hm(e), cells = [], i;
    for (i = 0; i < 24; i++) cells.push(false);
    if (!S || !E) return cells;
    if (S.h === E.h && S.m === E.m) return cells;
    var sh = S.h, eh = (E.h + (E.m > 0 ? 1 : 0)) % 24;
    if (sh === eh) { for (i = 0; i < 24; i++) cells[i] = true; return cells; }
    i = sh;
    while (i !== eh) { cells[i] = true; i = (i + 1) % 24; }
    return cells;
  }
  function cellsForList(wins) { // union; no windows configured -> all allowed, but a
    // configured-and-unparseable list must read as none allowed, not "always"
    var cells = [], i, allAllowed = wins.length === 0 && !wins.hadInput;
    for (i = 0; i < 24; i++) cells.push(allAllowed);
    wins.forEach(function(w) {
      var c = winCells(w.s, w.e);
      for (i = 0; i < 24; i++) if (c[i]) cells[i] = true;
    });
    return cells;
  }
  function minuteMask(s, e) { // 1440 booleans for one window, wrap-aware
    var S = hm(s), E = hm(e), m = [], i;
    for (i = 0; i < 1440; i++) m.push(false);
    if (!S || !E) return m;
    var from = S.h * 60 + S.m, to = E.h * 60 + E.m;
    if (from === to) return m;
    i = from;
    while (i !== to) { m[i] = true; i = (i + 1) % 1440; }
    return m;
  }
  function windowMinutes(w) { // length of one window in minutes, wrap-aware
    var S = hm(w.s), E = hm(w.e);
    if (!S || !E) return 0;
    var d = (E.h * 60 + E.m) - (S.h * 60 + S.m);
    if (d < 0) d += 1440;
    return d;
  }
  function weeklySleepMinutes(wins, idleMinutes, sleepDaysCsv) {
    // Used for the savings projection. A day-restricted window must only be
    // counted on the days it actually applies (capped by the globally
    // allowed days, which always win) - summing every window's length across
    // every allowed day, regardless of its own day list, overstates a
    // weekend-only window by roughly 7/2 (it would be projected as if it
    // also ran on the 5 weekdays it never does).
    var idle = idleMinutes || 0;
    var allowedDays = String(sleepDaysCsv || '').split(',').filter(function(x) { return x !== ''; }).map(function(x) { return +x; });
    var weekly = 0;
    allowedDays.forEach(function(day) {
      var perDay;
      if (!wins.length) {
        // Same "nothing configured" vs "configured but unparseable"
        // distinction cellsForList makes - otherwise the headline savings
        // figure can say "up to 24h" directly under a strip that is
        // correctly showing no sleep is possible at all.
        perDay = wins.hadInput ? 0 : 1440 - idle;
      } else {
        perDay = 0;
        wins.forEach(function(w) {
          if (w.days && w.days.split('.').indexOf(String(day)) < 0) return;
          perDay += Math.max(0, windowMinutes(w) - (w.idle ? +w.idle : idle));
        });
      }
      weekly += Math.max(0, Math.min(1440, perDay));
    });
    return { weekly: weekly, days: allowedDays.length };
  }
  function wireDaychips(container, opts) {
    // Shared click/keyboard/ARIA wiring for a set of .swm-daychip elements,
    // used both by the global Days row and by each window's own day picker.
    opts = opts || {};
    container.querySelectorAll('.swm-daychip').forEach(function(ch) {
      var toggle = function() {
        ch.classList.toggle('off');
        // some callers (a window's own days) must always keep at least one
        // day selected - an empty list is indistinguishable from "no suffix"
        if (opts.minOne && !container.querySelector('.swm-daychip:not(.off)')) ch.classList.toggle('off');
        ch.setAttribute('aria-checked', ch.classList.contains('off') ? 'false' : 'true');
        if (opts.onToggle) opts.onToggle();
      };
      ch.setAttribute('role', 'checkbox');
      ch.setAttribute('tabindex', '0');
      ch.setAttribute('aria-checked', ch.classList.contains('off') ? 'false' : 'true');
      ch.addEventListener('click', toggle);
      ch.addEventListener('keydown', function(ev) {
        if (ev.key === ' ' || ev.key === 'Enter' || ev.keyCode === 32 || ev.keyCode === 13) { ev.preventDefault(); toggle(); }
      });
    });
  }
  function addSegment(wins, a, b) {
    // Merge drag segment (hours a..b inclusive, forward from a) into the
    // window list. Returns the new list, or null when the result covers the
    // whole day (caller clears to "always"). Windows the segment overlaps or
    // touches are absorbed (their minutes snap to whole hours); others stay.
    var seg = {}, i;
    for (i = a; ; i = (i + 1) % 24) { seg[i] = true; if (i === b) break; }
    // Compare in minutes, not whole hours: a window fine-tuned in the rows
    // (say 14:15-14:45) must not be swallowed by a drag on a neighbouring hour
    // that it never actually touches.
    var segMin = [], k;
    for (k = 0; k < 1440; k++) segMin.push(false);
    for (k = a * 60; k !== ((b + 1) % 24) * 60; k = (k + 1) % 1440) segMin[k] = true;
    var keep = [], touched = [];
    wins.forEach(function(w) {
      var wm = minuteMask(w.s, w.e), touches = false, j;
      for (j = 0; j < 1440 && !touches; j++) {
        if (wm[j] && (segMin[j] || segMin[(j + 1) % 1440] || segMin[(j + 1439) % 1440])) touches = true;
      }
      if (touches) touched.push(w); else keep.push(w);
    });
    // Merging touched windows into one segment can only carry one set of
    // options forward. When they all agree (days, action, idle, wake flag -
    // including "none set") those survive; otherwise a drag must not silently
    // erase somebody's day limit or turn a shutdown window into a sleep one,
    // so a disagreeing window is left exactly as it was instead of being
    // absorbed - the new segment then just covers the cells dragged. Action
    // is the exception: it is the only field that can create a conflict, so
    // the first touched window's action is carried forward regardless of
    // agreement - a drag across a sleep window and a shutdown window still
    // ends in a visible conflict, which is the honest outcome.
    var sig = function(w) { return (w.days || '') + '|' + (w.action || '') + '|' + (w.idle || '') + '|' + (w.nowake ? 1 : 0); };
    var base = touched.length ? touched[0] : { days: '' };
    var agree = touched.every(function(w) { return sig(w) === sig(base); });
    touched.forEach(function(w) {
      if (agree) { var c = winCells(w.s, w.e); for (var j = 0; j < 24; j++) if (c[j]) seg[j] = true; }
      else keep.push(w);
    });
    var cells = [], count = 0;
    for (i = 0; i < 24; i++) { cells[i] = !!seg[i]; if (cells[i]) count++; }
    if (count >= 24) return null;
    var start = -1;
    for (i = 0; i < 24; i++) if (cells[i] && !cells[(i + 23) % 24]) { start = i; break; }
    var len = 0; i = start;
    while (cells[i] && len < 24) { len++; i = (i + 1) % 24; }
    var merged = { s: pad(start) + ':00', e: pad((start + len) % 24) + ':00' };
    if (agree && base.days) merged.days = base.days;
    if (base.action) merged.action = base.action;
    if (agree && base.idle) merged.idle = base.idle;
    if (agree && base.nowake) merged.nowake = true;
    keep.push(merged);
    return keep;
  }
  function init(o) {
    var dragging = false, anchor = null, dragBase = null, hasInvalid = false;
    // Per-window day chips reuse the same labels already rendered for the
    // global Days row, so there is exactly one place that knows their names.
    var dayLabels = [];
    o.daysContainer.querySelectorAll('.swm-daychip').forEach(function(ch) { dayLabels.push((ch.textContent || '').trim()); });
    if (dayLabels.length !== 7) dayLabels = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
    function windows() { return parseWindows(o.winsHidden.value); }
    function render() {
      var wins = windows(), cells = cellsForList(wins), acts = cellActions(wins, defaultAction());
      var kids = o.stripEl.querySelectorAll('.swm-cell');
      for (var i = 0; i < 24; i++) {
        kids[i].className = 'swm-cell' + (cells[i] ? ' on' : '') +
          (acts[i] === 'shutdown' ? ' shutdown' : acts[i] === 'mixed' ? ' mixed' : '');
      }
      renderMarkers();
    }
    function defaultAction() { return (o.defaultAction && o.defaultAction()) || 'sleep'; }
    function globalIdle() { return (o.globalIdle && o.globalIdle()) || ''; }
    function setWindows(wins) {
      o.winRows.querySelectorAll('.swm-win-row').forEach(function(r) { r.remove(); });
      (wins || []).forEach(function(w) { buildWinRow(w); });
      syncWins();
    }
    function rowWindow(r) { // the window a row describes, or null while it is incomplete
      var s = r.querySelector('.swm-win-s').value, e = r.querySelector('.swm-win-e').value;
      if (!hm(s) || !hm(e)) return null;
      var w = { s: s, e: e, days: '' };
      if (r.querySelector('.swm-win-daysel').value === 'pick') {
        var picked = [];
        r.querySelectorAll('.swm-win-daychips .swm-daychip').forEach(function(ch, i) {
          if (!ch.classList.contains('off')) picked.push(i);
        });
        w.days = picked.join('.');
      }
      var a = r.querySelector('.swm-win-action').value; if (a) w.action = a;
      var iv = r.querySelector('.swm-win-idle').value;
      if (iv !== '') {
        if (!/^\d+$/.test(iv) || +iv < 1 || +iv > 1440) return null;
        w.idle = String(+iv);
      }
      if (effectiveAction(w, defaultAction()) === 'shutdown' && !r.querySelector('.swm-win-wake').checked) w.nowake = true;
      return w;
    }
    function refreshRow(r) {
      // Texts that depend on the rest of the page: the default action's name,
      // the global idle as placeholder, and whether the wake tick applies.
      var dflt = defaultAction();
      var sel = r.querySelector('.swm-win-action');
      sel.options[0].textContent = (o.winDefaultText || 'Default') + ' (' + (dflt === 'shutdown' ? (o.winShutdownText || 'Shut down') : (o.winSleepText || 'Sleep')) + ')';
      r.querySelector('.swm-win-idle').placeholder = globalIdle();
      var eff = sel.value || dflt;
      r.querySelector('.swm-win-wakelbl').style.display = eff === 'shutdown' ? '' : 'none';
      r.classList.toggle('swm-win-shutdown', eff === 'shutdown');
    }
    function syncWins(quiet) {
      var l = [], valid = [];
      hasInvalid = false;
      o.winRows.querySelectorAll('.swm-win-row').forEach(function(r) {
        var raw = r.querySelector('.swm-win-raw'), w;
        if (raw) {
          var parsed = parseWindows(raw.value);
          w = parsed.length === 1 && raw.value.indexOf(',') < 0 ? parsed[0] : null;
          // Keep unresolved tokens in the submission so server validation also
          // refuses them. An empty raw row is not an intentional deletion.
          l.push(w ? windowToken(w) : (raw.value.trim() || 'invalid'));
        } else {
          refreshRow(r);
          w = rowWindow(r);
          l.push(w ? windowToken(w) : 'invalid');
        }
        var badRow = !w || windowMinutes(w) === 0;
        hasInvalid = hasInvalid || badRow;
        r.classList.toggle('swm-win-bad', badRow);
        r.title = badRow ? (o.winInvalidText || 'Correct or remove this window') : '';
        if (w) valid.push({ row: r, w: w });
        r.classList.remove('swm-win-conflict');
      });
      if (o.onInvalid) o.onInvalid(hasInvalid);
      // Two rows, two answers for the same minute: mark both and tell the page,
      // which refuses to save until one of them changes.
      var bad = conflicts(valid.map(function(v) { return v.w; }), defaultAction(), o.daysHidden.value);
      bad.forEach(function(p) { valid[p[0]].row.classList.add('swm-win-conflict'); valid[p[1]].row.classList.add('swm-win-conflict'); });
      if (o.onConflict) o.onConflict(bad.length > 0);
      o.winsHidden.value = l.join(',');
      render();
      if (!quiet) changed();
    }
    function hiCells(on) { // clear or apply .hi based on the given row's window
      o.stripEl.querySelectorAll('.swm-cell.hi').forEach(function(c) { c.classList.remove('hi'); });
      if (!on) return;
      var c = winCells(on.querySelector('.swm-win-s').value, on.querySelector('.swm-win-e').value);
      var kids = o.stripEl.querySelectorAll('.swm-cell');
      for (var i = 0; i < 24; i++) if (c[i]) kids[i].classList.add('hi');
    }
    function buildRawRow(token) {
      var r = document.createElement('div'); r.className = 'swm-win-row';
      r.appendChild(document.createTextNode(o.winInvalidText || 'Correct or remove this window'));
      var input = document.createElement('input');
      input.type = 'text'; input.className = 'swm-win-raw'; input.value = token;
      input.addEventListener('input', function() { syncWins(); });
      r.appendChild(input);
      var del = document.createElement('a'); del.href = '#'; del.className = 'swm-win-del'; del.textContent = '\u2715';
      del.addEventListener('click', function(ev) { ev.preventDefault(); r.remove(); syncWins(); });
      r.appendChild(del); o.winRows.appendChild(r);
    }
    function buildWinRow(w) {
      w = w || { s: '', e: '', days: '' };
      var r = document.createElement('div');
      r.className = 'swm-win-row';
      var mk = function(cls, val) {
        var inp = document.createElement('input');
        inp.type = 'time'; inp.className = cls; inp.value = val || '';
        inp.addEventListener('change', function() { syncWins(); });
        inp.addEventListener('focus', function() { hiCells(r); });
        inp.addEventListener('blur', function() { hiCells(null); });
        return inp;
      };
      r.appendChild(document.createTextNode(o.winText || 'between '));
      r.appendChild(mk('swm-win-s', w.s));
      r.appendChild(document.createTextNode(' and '));
      r.appendChild(mk('swm-win-e', w.e));

      var sel = document.createElement('select');
      sel.className = 'swm-win-daysel';
      var optAll = document.createElement('option');
      optAll.value = ''; optAll.textContent = o.winAllDaysText || 'All allowed days';
      var optPick = document.createElement('option');
      optPick.value = 'pick'; optPick.textContent = o.winPickDaysText || 'Chosen days\u2026';
      sel.appendChild(optAll); sel.appendChild(optPick);
      sel.value = w.days ? 'pick' : '';
      r.appendChild(sel);

      var chips = document.createElement('span');
      chips.className = 'swm-win-daychips';
      chips.style.display = sel.value === 'pick' ? '' : 'none';
      // fresh "pick" (no days yet): start with every day on, same convention
      // as the global Days row, so the user only has to click off what they
      // want to exclude (e.g. two clicks for a weekday-only window)
      var onDays = String(w.days || '').split('.');
      dayLabels.forEach(function(name, i) {
        var ch = document.createElement('span');
        ch.className = 'swm-daychip swm-daychip-sm' + (w.days && onDays.indexOf(String(i)) < 0 ? ' off' : '');
        ch.textContent = name.slice(0, 2);
        ch.title = name;
        chips.appendChild(ch);
      });
      wireDaychips(chips, { minOne: true, onToggle: function() { syncWins(); } });
      r.appendChild(chips);
      sel.addEventListener('change', function() {
        chips.style.display = sel.value === 'pick' ? '' : 'none';
        syncWins();
      });

      // What this window does, how long it waits, and whether a sleeping
      // server is woken for it. Blank idle = the global setting.
      var act = document.createElement('select');
      act.className = 'swm-win-action';
      [['', ''], ['sleep', o.winSleepText || 'Sleep'], ['shutdown', o.winShutdownText || 'Shut down']].forEach(function(p) {
        var op = document.createElement('option'); op.value = p[0]; op.textContent = p[1]; act.appendChild(op);
      });
      act.value = w.action || '';
      r.appendChild(document.createTextNode(' '));
      r.appendChild(act);
      var idle = document.createElement('input');
      idle.type = 'number'; idle.className = 'swm-win-idle'; idle.min = 1; idle.max = 1440; idle.value = w.idle || '';
      r.appendChild(document.createTextNode(' ' + (o.winIdleText || 'after') + ' '));
      r.appendChild(idle);
      r.appendChild(document.createTextNode(' min'));
      var wakeLbl = document.createElement('label');
      wakeLbl.className = 'swm-win-wakelbl';
      var wake = document.createElement('input');
      wake.type = 'checkbox'; wake.className = 'swm-win-wake'; wake.checked = !w.nowake;
      wakeLbl.appendChild(wake);
      wakeLbl.appendChild(document.createTextNode(' ' + (o.winWakeText || 'wake the server to shut it down')));
      r.appendChild(wakeLbl);
      [act, idle, wake].forEach(function(el) { el.addEventListener('change', function() { syncWins(); }); });

      var del = document.createElement('a');
      del.href = '#'; del.className = 'swm-win-del'; del.textContent = '\u2715';
      del.addEventListener('click', function(ev) { ev.preventDefault(); r.remove(); syncWins(); });
      r.appendChild(document.createTextNode(' '));
      r.appendChild(del);
      r.addEventListener('mouseenter', function() { hiCells(r); });
      r.addEventListener('mouseleave', function() { hiCells(null); });
      o.winRows.appendChild(r);
      refreshRow(r);
    }
    function build() {
      if (o.stripEl.querySelector('.swm-cell')) return;   // already built
      for (var i = 0; i < 24; i++) {
        var c = document.createElement('div');
        c.className = 'swm-cell'; c.dataset.h = i;
        c.addEventListener('mousedown', function(ev) {
          dragging = true; anchor = +ev.target.dataset.h;
          dragBase = windows();
          paint(anchor); ev.preventDefault();
        });
        c.addEventListener('mouseenter', function(ev) {
          if (dragging) { paint(+ev.target.dataset.h); return; }
          hiRowFor(+ev.target.dataset.h);
        });
        o.stripEl.appendChild(c);
      }
      o.stripEl.addEventListener('mouseleave', function() { if (!dragging) hiRow(null); });
      document.addEventListener('mouseup', function() { dragging = false; });
      // touch devices: mouseenter never fires during a drag, so track the cell
      // under the finger instead
      o.stripEl.addEventListener('touchstart', function(ev) {
        var t = ev.touches[0], el = document.elementFromPoint(t.clientX, t.clientY);
        if (!el || !el.classList.contains('swm-cell')) return;
        dragging = true; anchor = +el.dataset.h; dragBase = windows(); paint(anchor);
        ev.preventDefault();
      }, {passive: false});
      o.stripEl.addEventListener('touchmove', function(ev) {
        if (!dragging) return;
        var t = ev.touches[0], el = document.elementFromPoint(t.clientX, t.clientY);
        if (el && el.classList.contains('swm-cell')) paint(+el.dataset.h);
        ev.preventDefault();
      }, {passive: false});
      document.addEventListener('touchend', function() { dragging = false; });
    }
    function hiRow(row) {
      o.winRows.querySelectorAll('.swm-win-row.hi').forEach(function(r) { r.classList.remove('hi'); });
      if (row) row.classList.add('hi');
    }
    function hiRowFor(hour) { // highlight the row whose window covers this hour
      var found = null;
      o.winRows.querySelectorAll('.swm-win-row').forEach(function(r) {
        if (found || r.querySelector('.swm-win-raw')) return;
        var c = winCells(r.querySelector('.swm-win-s').value, r.querySelector('.swm-win-e').value);
        if (c[hour]) found = r;
      });
      hiRow(found);
    }
    function paint(h) {
      // Resolve invalid rows explicitly; a strip drag must not discard them.
      if (hasInvalid) return;
      var a = anchor, b = h;
      if (a > b) { var t = a; a = b; b = t; }
      setWindows(addSegment(dragBase, a, b) || []);
    }
    function renderMarkers() {
      o.stripEl.querySelectorAll('.swm-marker').forEach(function(m) { m.remove(); });
      wakeList().forEach(function(w) {
        var t = hm(w.time); if (!t) return;
        var m = document.createElement('div');
        m.className = 'swm-marker'; m.textContent = '⏰';
        m.title = w.time + (w.label ? ' (' + w.label + ')' : '');
        m.style.left = (((t.h * 60 + t.m) / 1440) * 100) + '%';
        o.stripEl.appendChild(m);
      });
    }
    // onChange marks the form dirty and un-greys Apply. It must fire for user
    // edits but NOT while init is building the rows from saved config, or the
    // page would load already claiming unsaved changes.
    var ready = false;
    function changed() { if (ready && o.onChange) o.onChange(); }

    function wakeList() {
      var out = [];
      o.wakeRows.querySelectorAll('.swm-wake-row').forEach(function(r) {
        var time = r.querySelector('.swm-wake-time').value;
        var label = r.querySelector('.swm-wake-label').value.replace(/[,="\\]/g, '');
        if (hm(time)) out.push({ time: time, label: label });
      });
      return out;
    }
    function syncWakes() {
      o.wakeHidden.value = wakeList().map(function(w) { return w.time + (w.label ? '=' + w.label : ''); }).join(',');
      o.addBtn.style.display = o.wakeRows.querySelectorAll('.swm-wake-row').length >= (o.maxWakes || 4) ? 'none' : '';
      renderMarkers();
      changed();
    }
    function addWakeRow(time, label) {
      var r = document.createElement('div');
      r.className = 'swm-wake-row';
      r.appendChild(document.createTextNode('Wake at '));
      var ti = document.createElement('input');
      ti.type = 'time'; ti.className = 'swm-wake-time'; ti.value = time || '';
      ti.addEventListener('change', syncWakes);
      ti.addEventListener('input', syncWakes);
      r.appendChild(ti);
      r.appendChild(document.createTextNode(' label: '));
      var li = document.createElement('input');
      li.type = 'text'; li.className = 'swm-wake-label'; li.maxLength = 20; li.value = label || '';
      li.addEventListener('change', syncWakes);
      li.addEventListener('input', syncWakes);
      r.appendChild(li);
      r.appendChild(document.createTextNode(' '));
      var del = document.createElement('a');
      del.href = '#'; del.className = 'swm-wake-del'; del.textContent = '\u2715';
      del.addEventListener('click', function(ev) { ev.preventDefault(); r.remove(); syncWakes(); });
      r.appendChild(del);
      o.wakeRows.appendChild(r); syncWakes();
    }
    function syncDays() {
      var days = [];
      o.daysContainer.querySelectorAll('.swm-daychip').forEach(function(ch, i) {
        if (!ch.classList.contains('off')) days.push(i);
      });
      o.daysHidden.value = days.join(',');
    }
    // wire up
    build();
    wireDaychips(o.daysContainer, { onToggle: function() { syncDays(); syncWins(); } });
    o.addBtn.addEventListener('click', function(ev) { ev.preventDefault(); addWakeRow('', ''); });
    o.addWinBtn.addEventListener('click', function(ev) { ev.preventDefault(); buildWinRow(null); syncWins(); });
    (o.wakeHidden.value || '').split(',').forEach(function(e, idx) {
      if (!e || idx >= (o.maxWakes || 4)) return;
      var i = e.indexOf('=');
      addWakeRow(i < 0 ? e : e.slice(0, i), i < 0 ? '' : e.slice(i + 1));
    });
    var initial = String(o.winsHidden.value || '').trim().replace(/\s*,\s*/g, ',');
    if (initial) initial.split(',').forEach(function(token) {
      var parsed = parseWindows(token);
      if (parsed.length === 1) buildWinRow(parsed[0]); else buildRawRow(token);
    });
    render();
    // Establishes conflict marks and the onConflict state for a saved
    // schedule without firing onChange, so the page does not load claiming
    // unsaved edits.
    syncWins(true);
    ready = true;
    return { rerender: function(quiet) { syncWins(quiet); } };
  }
  return { init: init, parseWindows: parseWindows, windowToken: windowToken, effectiveAction: effectiveAction,
           conflicts: conflicts, cellActions: cellActions, warnings: warnings,
           windowMinutes: windowMinutes, weeklySleepMinutes: weeklySleepMinutes, cellsForList: cellsForList,
           addSegment: addSegment, winCells: winCells };
})();
