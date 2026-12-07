#!/bin/bash
# include/arraydisks.php - the slots offered as sleep exclusions, and the label
# that has to make one row distinguishable from the next.
#
# Runs against the real file via php, same convention as test_update_php.sh.
source "$(dirname "$0")/harness.sh"
INC="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/include/arraydisks.php"

if ! command -v php >/dev/null 2>&1; then
  echo "$(basename "$0"): SKIPPED (php not installed)"
  exit 0
fi

# A sample server's shape: a parity slot that was never filled, two spinning data
# disks, one spun down, a removed disk4, and a pool that is none of its business.
cat >"$TMP/disks.ini" <<'EOF'
["parity"]
name="parity"
device=""
id=""
size="0"
status="DISK_NP_DSBL"
type="Parity"
["disk1"]
name="disk1"
device="sdb"
id="ST28000NM000C-3WM103_ZXA00001"
size="27344764876"
spundown="0"
type="Data"
["disk2"]
name="disk2"
device="sdc"
id="TOSHIBA_MG10AFA22TE_Y4C0001"
size="21474836480"
spundown="1"
type="Data"
["disk4"]
name="disk4"
device=""
id=""
size="0"
status="DISK_NP"
type="Data"
["cache"]
name="cache"
device="nvme0n1"
id="SSD-DDD"
size="976762584"
spundown="0"
type="Cache"
EOF

mkdir -p "$TMP/mnt/disk1/appdata" "$TMP/mnt/disk1/Media" "$TMP/mnt/disk1/.hidden"
: >"$TMP/mnt/disk1/loose.txt"
mkdir -p "$TMP/mnt/disk2/Backups"      # spun down: must not be read

cat >"$TMP/runner.php" <<'EOF'
<?php
require getenv('INC_PHP');
$d = swm_array_disks(getenv('TMPD').'/disks.ini', getenv('TMPD').'/mnt');
echo implode(',', array_keys($d)), "\n";
foreach ($d as $slot => $i) echo "$slot|{$i['label']}|", implode('+', $i['shares']), "\n";
EOF
run() { INC_PHP="$INC" TMPD="$TMP" php "$TMP/runner.php"; }
out=$(run)
row() { echo "$out" | grep "^$1|"; }

# --- only slots that actually hold a disk ----------------------------------
assert_eq "disk1,disk2" "$(echo "$out" | sed -n 1p)" \
  "empty slots and pools are not offered as array exclusions"

# --- a row you can tell apart ----------------------------------------------
assert_eq "disk1|28 TB &middot; appdata, Media|appdata+Media" "$(row disk1)" \
  "a spinning disk is named by size and by what lives on it"
assert_eq "disk2|22 TB|" "$(row disk2)" \
  "a spun-down disk gets its size only - reading its shares would wake it"

# --- the share list is a list of shares, not of everything -----------------
case "$(row disk1)" in *loose.txt*) hit=yes ;; *) hit=no ;; esac
assert_eq no "$hit" "a stray file at the top of a disk is not a share"
case "$(row disk1)" in *hidden*) hit=yes ;; *) hit=no ;; esac
assert_eq no "$hit" "and neither is a dot directory"

# --- sizes stay readable across the range ----------------------------------
sed -i.bak 's/27344764876/3907018532/' "$TMP/disks.ini"    # 4 TB
assert_eq "4 TB" "$(run | grep '^disk1|' | cut -d'|' -f2 | cut -d' ' -f1-2)" \
  "a smaller disk keeps one decimal place rather than rounding to nothing"
sed -i.bak 's/3907018532/244198584/' "$TMP/disks.ini"      # 250 GB
assert_eq "250 GB" "$(run | grep '^disk1|' | cut -d'|' -f2 | cut -d' ' -f1-2)" \
  "and a disk under a terabyte is shown in GB"

# --- a share name cannot inject markup into the page -----------------------
# The label is echoed raw so the middot renders, which makes escaping this
# function's job rather than the caller's.
mkdir -p "$TMP/mnt/disk1/<b>bold"
case "$(run | grep '^disk1|')" in *'&lt;b&gt;'*) hit=yes ;; *) hit=no ;; esac
assert_eq yes "$hit" "a share named with markup is escaped, not rendered"

finish
