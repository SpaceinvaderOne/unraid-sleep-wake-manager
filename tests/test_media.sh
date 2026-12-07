#!/bin/bash
source "$(dirname "$0")/harness.sh"
DAEMON="$(dirname "$0")/../source/sleep.wake.manager/usr/local/emhttp/plugins/sleep.wake.manager/scripts/sleepwake"
SWM_LIB=1 source "$DAEMON"; swm_defaults

# curl stub: returns fixtures based on the URL it is asked for
stub curl <<'EOF'
#!/bin/bash
url="${@: -1}"
case "$url" in
  *plex-2*)  echo '<MediaContainer size="2"><Video/></MediaContainer>' ;;
  *plex-0*)  echo '<MediaContainer size="0"></MediaContainer>' ;;
  *emby-play*)   echo '[{"Id":"a","NowPlayingItem":{"Name":"x"}},{"Id":"b"},{"Id":"c","NowPlayingItem":{"Name":"y"}}]' ;;
  *emby-idle*)   echo '[{"Id":"a"},{"Id":"b"}]' ;;
  *down*)    exit 7 ;;
  *garbage*) echo 'not json or xml' ;;
  *) echo '[]' ;;
esac
EOF

assert_eq 2 "$(swm_media_count plex http://plex-2 tok)" "plex: 2 active streams"
assert_eq 0 "$(swm_media_count plex http://plex-0 tok)" "plex: 0 streams"
assert_eq 2 "$(swm_media_count emby http://emby-play key)" "emby: counts only NowPlayingItem sessions"
assert_eq 0 "$(swm_media_count emby http://emby-idle key)" "emby: idle clients are not streams"
assert_eq 0 "$(swm_media_count jellyfin http://emby-idle key)" "jellyfin uses the emby path"
assert_eq ERR "$(swm_media_count emby http://down key)" "unreachable server -> ERR"
assert_eq ERR "$(swm_media_count emby http://garbage key)" "unusable reply -> ERR"
assert_eq ERR "$(swm_media_count plex '' tok)" "empty url -> ERR"

# gate: disabled servers never block
assert_rc 0 "all media disabled -> open gate" swm_gate_media

swm_plexEnable=yes swm_plexUrl=http://plex-2 swm_plexToken=tok
assert_rc 1 "plex streaming closes the gate" swm_gate_media
swm_plexUrl=http://plex-0
assert_rc 0 "plex idle opens the gate" swm_gate_media

# an unreachable enabled server must NOT block sleep (just logs)
swm_plexUrl=http://down
assert_rc 0 "unreachable plex does not block sleep" swm_gate_media
swm_plexEnable=no

swm_embyEnable=yes swm_embyUrl=http://emby-play swm_embyKey=key
assert_rc 1 "emby streaming closes the gate" swm_gate_media
swm_embyUrl=http://emby-idle
assert_rc 0 "emby idle opens the gate" swm_gate_media
finish
