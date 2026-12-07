<?PHP
/* Sleep & Wake Manager - Sleep button on the Array Operation page.
 * GPL-2.0. Replaces the Sleep button of Dynamix S3 Sleep by Ronald van den
 * Berg (bonienl), keeping the same position and appearance.
 *
 * Rendered by the webGUI because the plugin registers itself under
 * [display] sleep= in dynamix.cfg. Nothing is shown while the old
 * dynamix.s3.sleep plugin is still installed, so the two can never present
 * two sleep buttons at once. */
$swm = 'sleep.wake.manager';
$swmLegacy = is_file('/var/log/plugins/dynamix.s3.sleep.plg') || is_file('/boot/config/plugins/dynamix.s3.sleep.plg');
if ($swmLegacy) return;
$swmCsrf = (string)(@parse_ini_file('/var/local/emhttp/var.ini')['csrf_token'] ?? '');
?>
<script>
var SwmButton = {
  ctl: '/plugins/<?=$swm?>/include/control.php',
  csrf: '<?=htmlspecialchars($swmCsrf)?>',
  names: {inhibit:"_(Inhibit)_", schedule:"_(Schedule)_", parity:"_(Parity / rebuild)_", pools:"_(Storage pools)_", mover:"_(Mover)_",
          vms:"_(Virtual machines)_", process:"_(Processes)_", media:"_(Media streaming)_",
          disks:"_(Disk activity)_", network:"_(Network)_", sessions:"_(User sessions)_",
          smb:"_(SMB files)_", hosts:"_(Monitored hosts)_"},
  esc: function(s) { return String(s == null ? '' : s).replace(/[&<>"']/g, function(ch) {
    return {'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[ch]; }); },
  go: function() {
    // Ask the daemon what is currently true before doing anything, so the
    // user is told what would be interrupted rather than finding out after.
    $.post(SwmButton.ctl, {action: 'preflight', csrf_token: SwmButton.csrf}, function(r) {
      if (!r.ok) { SwmButton.confirm("_(The current conditions could not be checked)_.", true); return; }
      var busy = (r.checks || []).filter(function(c) { return c.state !== 'ok'; });
      if (!busy.length) { SwmButton.confirm('', false); return; }
      var html = '<div style="text-align:left"><p>_(These conditions are not met right now)_:</p><ul style="margin:6px 0 0 18px">';
      busy.forEach(function(c) {
        html += '<li>' + SwmButton.esc(SwmButton.names[c.name] || c.name) +
                (c.reason ? ' &mdash; ' + SwmButton.esc(c.reason) : '') + '</li>';
      });
      html += '</ul></div>';
      SwmButton.confirm(html, true);
    }, 'json').fail(function() { SwmButton.confirm("_(The current conditions could not be checked)_.", true); });
  },
  confirm: function(detail, anyway) {
    swal({title: anyway ? "_(Sleep anyway)_?" : "_(Put the server to sleep)_?",
          text: (detail ? detail + '<p>' : '<p>') +
                "_(The server will suspend to RAM. Anything with passed-through hardware or a failing pre-sleep step will still stop it)_.</p>",
          html: true, type: anyway ? "warning" : "info", showCancelButton: true,
          confirmButtonText: anyway ? "_(Sleep anyway)_" : "_(Sleep)_", cancelButtonText: "_(Cancel)_"},
      function(ok) { if (ok) SwmButton.sleep(); });
  },
  sleep: function() {
    $('#swm-sleepbtn').val("_(Sleeping)_...").prop('disabled', true);
    if (typeof showNotice == 'function') showNotice("_(Going to sleep)_...");
    $.post(SwmButton.ctl, {action: 'sleep_now', csrf_token: SwmButton.csrf}, function() {
      setTimeout(function() { location.reload(); }, 4000);
    }, 'json');
  }
};
</script>

<!-- Markup mirrors the stock Array Operation rows exactly (same classes and
     the buttons-spaced wrapper) so the button lines up with Reboot/Shutdown
     above it; the old plugin omitted these and sat slightly right of them. -->
<table markdown="1" class="ArrayOperation-Table array_status noshift">
 <tr><td></td><td><span class="buttons-spaced"><input type="button" id="swm-sleepbtn" value="_(Sleep)_" onclick="SwmButton.go()"></span></td>
 <td>**_(Sleep)_** _(checks the current conditions first, then suspends the server)_.<br>_(Settings, schedules and the activity log are under)_ <a href="/Settings/SleepWake">_(Sleep &amp; Wake Manager)_</a>.</td></tr>
 <tr><td></td><td class="line" colspan="2"></td></tr>
</table>
