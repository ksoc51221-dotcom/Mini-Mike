#!/bin/zsh
# Round 19 S3: the Spotify Space probe matrix. The owner runs it in Terminal and answers any macOS prompt himself.
# Each row is one probe process with one send variant, started from the installed app with --spotifyfocusprobe.
# The probe plays one fixed public track over the current music. It writes only to its own log in
# ~/Library/Logs/merlin-probe/<time>/. This script never stops or restarts the running Merlin, never changes a
# system setting (it only reads two Mission Control keys with `defaults read`), and never answers a prompt.
#
# Usage: scripts/spotify-probe.sh          the whole matrix (S0 to S7)
#        scripts/spotify-probe.sh S2       only the rows of one scenario (S8: the first pick after a login)
# At each row: set up as told, press Return (s + Return skips the row), then click TextEdit within the delay.

set -u
ONLY="${1:-}"
if [[ -n $ONLY && $ONLY != S[0-8] ]]; then
  print "usage: scripts/spotify-probe.sh [S0 to S8]   (no argument: the whole matrix, S0 to S7)"
  exit 2
fi
APP="$HOME/Applications/Merlin.app"
BIN="$APP/Contents/MacOS/Merlin"
RUN="$HOME/Library/Logs/merlin-probe/$(date +%Y%m%d-%H%M%S)"
DELAY=6        # seconds from Return to the first measure: time to click TextEdit
CEILING=12     # the live guard ceiling; the probe computes its own end, this is only for the time hints

if [[ ! -x "$BIN" ]]; then
  print "Merlin is not installed at $BIN. Install the build first."
  exit 1
fi
mkdir -p "$RUN"

# LaunchServices start (the probe is its own responsible process, not a child of Terminal) when `open` has --env.
if open -h 2>&1 | grep -q -- '--env'; then
  START=launchservices
else
  START=terminal
fi
{
  print "probe matrix $(date)"
  print "start: $START"
  [[ $START == terminal ]] && print "limit: this macOS has no 'open --env'; every row starts as a child of Terminal"
} > "$RUN/header.txt"

# Read-only: the two Mission Control keys.
SWOOSH=$(defaults read com.apple.dock workspaces-auto-swoosh 2>/dev/null || print "unset")
SWITCH=$(defaults read -g AppleSpacesSwitchOnActivate 2>/dev/null || print "unset")
{
  print "workspaces-auto-swoosh: $SWOOSH"
  print "AppleSpacesSwitchOnActivate: $SWITCH"
} > "$RUN/mission-control.txt"
if [[ $SWOOSH == 0 || $SWITCH == 0 ]]; then
  print "WARNING: a Mission Control key reads 0 (workspaces-auto-swoosh $SWOOSH, AppleSpacesSwitchOnActivate $SWITCH)."
  print "         macOS does not switch Spaces on activation now, so a row can show 0 changes for that reason alone."
  print "WARNING: a Mission Control key reads 0 (workspaces-auto-swoosh $SWOOSH, AppleSpacesSwitchOnActivate $SWITCH)" >> "$RUN/header.txt"
fi

# Rough seconds per row: delay + one gap per pick + ceiling + 1 (the probe's own end time).
row_seconds() {
  local send=$1 picks=$2 seconds=$3 gap
  case $send in
    v3) gap=$((CEILING + 2)) ;;
    cold) gap=$((15 + 4 + CEILING + 1)) ;;
    *) gap=$((CEILING + 1)) ;;
  esac
  [[ -z $send ]] && { print $(( seconds > DELAY + CEILING + 1 ? seconds : DELAY + CEILING + 1 )); return; }
  print $((DELAY + picks * gap + CEILING + 1))
}

# row <id> <mode> <send or empty> <picks> <probe seconds> <instruction>
row() {
  local id=$1 mode=$2 send=$3 picks=$4 seconds=$5 text=$6
  local name="$id-$mode-${send:-none}"
  local log="$RUN/$name.log" answer secs
  [[ -n $ONLY && $ONLY != $id ]] && return
  secs=$(row_seconds "$send" "$picks" "$seconds")
  print ""
  print "== $name ($picks pick(s), about $secs s)"
  print "   $text"
  print -n "   Press Return to start (s = skip): "
  read -r answer
  if [[ $answer == s ]]; then
    print "   skipped"
    print "$name: skipped" >> "$RUN/summary.txt"
    return
  fi
  print "   Running. Click TextEdit within $DELAY s, then do not touch the Mac."
  : > "$RUN/$name.out"
  : > "$RUN/$name.err"
  if [[ $START == launchservices ]]; then
    open -n -W -g \
      --env "MERLIN_FOCUS_LOG=$log" --env "MERLIN_PROBE_MODE=$mode" --env "MERLIN_PROBE_SEND=$send" \
      --env "MERLIN_PROBE_PICKS=$picks" --env "MERLIN_PROBE_DELAY=$DELAY" --env "MERLIN_PROBE_ROW=$id" \
      --stdout "$RUN/$name.out" --stderr "$RUN/$name.err" \
      -a "$APP" --args --spotifyfocusprobe "$seconds"
  else
    MERLIN_FOCUS_LOG="$log" MERLIN_PROBE_MODE="$mode" MERLIN_PROBE_SEND="$send" MERLIN_PROBE_PICKS="$picks" \
      MERLIN_PROBE_DELAY="$DELAY" MERLIN_PROBE_ROW="$id" "$BIN" --spotifyfocusprobe "$seconds" > "$RUN/$name.out" 2> "$RUN/$name.err"
  fi
  if [[ ! -s "$log" ]]; then
    print "   no log: the probe refused or did not start (see $RUN/$name.out)"
    print "$name: no log" >> "$RUN/summary.txt"
    return
  fi
  print "$name:" >> "$RUN/summary.txt"
  if ! grep -q "started by:" "$log"; then
    print "   the installed Merlin is older than this probe (no 'started by' line): install the P2 build, run this row again"
    print "   OLD BUILD, row not valid" >> "$RUN/summary.txt"
  fi
  grep -E "started by|mission control|confound|row aborted|UNCLEAN|Spotify window|plays the probe track|result:|probe end" "$log" \
    | sed 's/^/   /' | tee -a "$RUN/summary.txt"
  if [[ -n $send && $send != cold ]] && grep -q "plays the probe track false" "$log"; then
    print "   SEND NOT CONFIRMED within 4 s: the probe track did not play after the send; do not count this row" | tee -a "$RUN/summary.txt"
    if [[ $mode == guard ]]; then
      print "   picks 2 and 3: send not confirmed by the player check" | tee -a "$RUN/summary.txt"
    fi
  fi
}

# The matrix. TextEdit is open with one window on this desktop (Space A) in every row.
scenario() {
  local id=$1 setup=$2 v
  for v in v1 v2 v3; do row "$id" observe "$v" 1 3 "$setup"; done
  for v in v1 v2 v3; do row "$id" guard "$v" 3 3 "$setup"; done
}

if [[ -z $ONLY || $ONLY == S0 ]]; then
  row S0 observe "" 1 30 "Sanity, no music: press Return, click TextEdit. About 10 s later switch to another desktop, wait 3 s, come back."
fi
scenario S1 "Put Spotify's window on this desktop, behind TextEdit. Press Return, then click TextEdit."
scenario S2 "Put Spotify's window on another desktop. Press Return, then click TextEdit."
scenario S3 "Put Spotify in full screen (its own Space). Press Return, then click TextEdit."
scenario S4 "Keep Spotify running and close all its windows (Cmd+W). Press Return, then click TextEdit."
DELAY=12       # S5 needs time to visit the third desktop first
scenario S5 "Spotify on another desktop; a third app with its only window on a third desktop. Press Return, click that app on its desktop, then come back and click TextEdit."
DELAY=6
row S6 observe v1 1 3 "Put Spotify on another desktop and hide it (Cmd+H). Press Return, then click TextEdit."
row S6 observe v2 1 3 "Put Spotify on another desktop and hide it (Cmd+H). Press Return, then click TextEdit."
row S6 guard v1 3 3 "Put Spotify on another desktop and hide it (Cmd+H). Press Return, then click TextEdit."
row S7 observe cold 1 3 "Quit Spotify (Cmd+Q) and wait until it is closed. Press Return, then click TextEdit."
row S7 guard cold 1 3 "Quit Spotify (Cmd+Q) and wait until it is closed. Press Return, then click TextEdit."
if [[ $ONLY == S8 ]]; then
  row S8 observe v1 1 3 "Right after a login, before any pick: Spotify on another desktop. Press Return, then click TextEdit."
fi

print ""
[[ -z $ONLY ]] && print "S8 (first pick after a login): after your next login, run: scripts/spotify-probe.sh S8"
print "Logs: $RUN"
