#!/bin/bash
# include/mask.php - what leaves the machine, and what never does.
#
# Two destinations share this module: a settings summary bound for a public
# forum, and a diagnostic bundle bound for a frontier model. Building it once
# is the only way those two can never drift apart, and the rules below are the
# ones that must hold no matter which caller is asking.
source "$(dirname "$0")/harness.sh"
INC="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/include/mask.php"

if ! command -v php >/dev/null 2>&1; then
  echo "$(basename "$0"): SKIPPED (php not installed)"
  exit 0
fi

run() { INC_PHP="$INC" php -r 'require getenv("INC_PHP"); '"$1"; }

# --- rule 1: a secret is never emitted, in any mode ------------------------
# Not "masked well" - never present. A Plex token has no diagnostic value that
# could justify the risk of it appearing in a forum post, so the only fact
# reported is that one exists.
assert_eq "set" "$(run 'echo swm_mask_secret("PLACEHOLDER_TEST_TOKEN");')" "a token becomes the fact that it is set"
assert_eq "not set" "$(run 'echo swm_mask_secret("");')" "and an absent one says so"
assert_eq "set" "$(run 'swm_mask_reset(true); echo swm_mask_secret("PLACEHOLDER_TEST_TOKEN");')" \
  "the opt-out does NOT expose secrets - it only affects names"

# --- rule 2: names become stable pseudonyms -------------------------------
# Stable is the whole trick. If container-3 meant different containers in
# different paragraphs, every relationship in the document would be a lie.
out=$(run 'swm_mask_reset();
  echo swm_mask_name("container","plex"), " ", swm_mask_name("container","sonarr"), " ",
       swm_mask_name("container","plex"), " ", swm_mask_name("vm","Homelab");')
assert_eq "container-1 container-2 container-1 vm-1" "$out" \
  "the same name always returns the same pseudonym, numbered per category in first-seen order"

out=$(run 'swm_mask_reset(true); echo swm_mask_name("container","plex");')
assert_eq "plex" "$out" "the opt-out keeps real names"

# --- rule 3: generic things are left alone --------------------------------
# disk1 and parity are identical on every Unraid server on earth. Masking them
# would cost clarity and buy nothing.
out=$(run 'swm_mask_reset(); echo swm_mask_disks("disk1,parity,viper,disk12");')
assert_eq "disk1, parity, pool-1, disk12" "$out" \
  "Unraid slot names stay; a user-chosen pool name does not"

# --- URLs keep what diagnoses, drop what identifies -----------------------
# The port says which service it is (32400 is Plex); the host is a private
# address that means nothing to a reader who cannot reach it.
assert_eq "http://…:32400" "$(run 'swm_mask_reset(); echo swm_mask_url("http://192.0.2.50:32400/web");')" \
  "a URL keeps its scheme and port and loses its host"
assert_eq "not set" "$(run 'echo swm_mask_url("");')" "an empty URL says so"
assert_eq "http://198.51.100.5:8096" "$(run 'swm_mask_reset(true); echo swm_mask_url("http://198.51.100.5:8096");')" \
  "the opt-out keeps the whole URL"

# --- a script body is a secret, but its size is a fact --------------------
# "set, 40 lines" versus "set, 2 lines" changes what somebody suspects when a
# pre-sleep script times out, and neither leaks what is in it.
assert_eq "set, 3 lines" "$(run 'echo swm_mask_script("a%0Ab%0Ac");')" "a script reports its length, never its contents"
assert_eq "set, 1 line" "$(run 'echo swm_mask_script("one");')" "one line is singular"
assert_eq "not set" "$(run 'echo swm_mask_script("");')" "and an empty one says so"
out=$(run 'echo swm_mask_script("curl%20-H%20%22token%3A%20PLACEHOLDER_SCRIPT_TOKEN%22");')
case "$out" in *PLACEHOLDER_SCRIPT_TOKEN*) hit=leaked ;; *) hit=safe ;; esac
assert_eq safe "$hit" "a credential pasted inside a script body never comes back out"

# --- MACs and hosts ------------------------------------------------------
assert_eq "2 devices" "$(run 'echo swm_mask_macs("aa:bb:cc:dd:ee:ff,11:22:33:44:55:66");')" \
  "MACs become a count - the vendor prefix identifies the hardware"
assert_eq "not set" "$(run 'echo swm_mask_macs("");')" "no MACs says so"
assert_eq "host-1, host-2" "$(run 'swm_mask_reset(); echo swm_mask_hosts("192.0.2.10, nas.example");')" \
  "addresses and hostnames alike become pseudonyms"

# --- the legend is for the user's screen, never for the document ----------
out=$(run 'swm_mask_reset(); swm_mask_name("container","plex"); swm_mask_name("pool","viper");
  foreach (swm_mask_legend() as $l) echo $l["pseudo"], "=", $l["real"], " ";')
assert_eq "container-1=plex pool-1=viper " "$out" "the legend maps every pseudonym back"

# --- free text is masked only where the names are already known -----------
# A regex loose enough to catch every possible name would mangle ordinary
# words, and a sentence quietly corrupted is worse than one never masked,
# because nobody can tell which happened.
out=$(run 'swm_mask_reset(); swm_mask_name("container","paperless-ngx");
  echo swm_mask_text("network 242 KB/s - mostly paperless-ngx");')
assert_eq "network 242 KB/s - mostly container-1" "$out" "a known name inside a sentence is replaced"

out=$(run 'swm_mask_reset(); swm_mask_name("container","plex");
  echo swm_mask_text("network 242 KB/s - mostly something-we-never-saw");')
assert_eq "network 242 KB/s - mostly something-we-never-saw" "$out" \
  "an unknown name is left alone rather than guessed at and mangled"

# Longest first, or a name containing another is half-substituted into
# nonsense - "plex-meta" would become "container-1-meta".
out=$(run 'swm_mask_reset(); swm_mask_name("container","plex"); swm_mask_name("container","plex-meta");
  echo swm_mask_text("plex-meta talks to plex");')
assert_eq "container-2 talks to container-1" "$out" "the longer name is substituted first"

out=$(run 'swm_mask_reset(true); swm_mask_name("container","plex"); echo swm_mask_text("mostly plex");')
assert_eq "mostly plex" "$out" "the opt-out leaves free text untouched"

# --- short names are matched by word, never by substring ------------------
# The synthetic username "al" occurs inside "Always", "Finally" and "local".
# These real words must stay intact, including case-insensitive collisions,
# while standalone occurrences of the two-letter name are masked.
out=$(run 'swm_mask_reset(); swm_mask_learn("user", ["al"]);
  echo swm_mask_text("Always local - Finally a film chosen by al on the couch, al agrees");')
assert_eq "Always local - Finally a film chosen by user-1 on the couch, user-1 agrees" "$out" \
  "the name is replaced only where it stands as a word"

# A learned candidate is promoted only when a document actually uses it, so
# the legend never lists thirty containers when the text mentions two.
out=$(run 'swm_mask_reset(); swm_mask_learn("container", ["plex", "sonarr"]);
  swm_mask_text("plex is busy");
  foreach (swm_mask_legend() as $l) echo $l["pseudo"], "=", $l["real"], " ";')
assert_eq "container-1=plex " "$out" "only the name the text used earns a legend entry"

finish
