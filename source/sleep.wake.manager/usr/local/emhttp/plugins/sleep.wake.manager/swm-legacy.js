/* Old-plugin migration actions, shared by the Status and Settings tabs so the
 * notice can live wherever it is most useful without duplicating the logic.
 * The page sets SwmLegacy.csrf before use. */
var SwmLegacy = {
  ctl: '/plugins/sleep.wake.manager/include/control.php',
  csrf: '',
  esc: function(s) { return String(s == null ? '' : s).replace(/[&<>"']/g, function(ch) {
    return {'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[ch]; }); },
  later: function(fn) {
    // sweetalert cannot stack: close the current one first or the page is left
    // with a dead overlay
    if ($('.sweet-alert').is(':visible')) { swal.close(); setTimeout(fn, 350); } else { fn(); }
  },
  removeNow: function() {
    setTimeout(function() {
      openPlugin('plugin remove dynamix.s3.sleep.plg', 'Remove old S3 Sleep plugin', '', 'refresh', 1);
    }, 300);
  },
  remove: function() {
    swal({title: 'Remove old plugin?',
          text: "This uninstalls Dynamix S3 Sleep using Unraid's plugin manager. Import its settings first if you want to keep them.",
          type: 'warning', showCancelButton: true, confirmButtonText: 'Remove', cancelButtonText: 'Cancel'},
      function(ok) { if (ok) SwmLegacy.removeNow(); });
  },
  import: function() {
    $.post(SwmLegacy.ctl, {action: 'import_legacy', csrf_token: SwmLegacy.csrf}, function(r) {
      if (!r.ok) {
        SwmLegacy.later(function() { swal('Import failed', SwmLegacy.esc(r.error || 'unknown error'), 'error'); });
        return;
      }
      var html = '<div style="text-align:left"><p>These settings were brought over from Dynamix S3 Sleep:</p><ul style="margin:6px 0 0 18px">';
      (r.summary || []).forEach(function(x) { html += '<li>' + SwmLegacy.esc(x) + '</li>'; });
      html += '</ul>';
      if (r.warnings && r.warnings.length) {
        html += '<p style="color:#e8a33d;margin-top:10px">Notes:</p><ul style="margin:6px 0 0 18px;color:#e8a33d">';
        r.warnings.forEach(function(w) { html += '<li>' + SwmLegacy.esc(w.replace(/^WARN:\s*/, '')) + '</li>'; });
        html += '</ul>';
      }
      html += '<p style="margin-top:10px">Remove the old plugin now to finish, or do it later from the notice at the top.</p></div>';
      SwmLegacy.later(function() {
        swal({title: 'Old settings imported', text: html, html: true, type: 'success',
              showCancelButton: true, confirmButtonText: 'Remove old plugin', cancelButtonText: 'Later'},
          function(remove) { if (remove) SwmLegacy.removeNow(); else location.reload(); });
      });
    }, 'json').fail(function() {
      SwmLegacy.later(function() { swal('Import failed', 'The request did not complete - check the system log', 'error'); });
    });
  }
};
