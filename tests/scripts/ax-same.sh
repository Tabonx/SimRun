#!/bin/zsh
# ax-same.sh <App.app> [launch arguments]: does a snapshot say the same with the accessibility support SkyRoom picks
# (axload.m) as with all of it (SCRIPT_AX_FULL=1, as UIKit loads it)? Runs the app both ways in the sandbox, opens every
# page its first screen leads to (screens.js, or the script in $SCREENS), and exits 1 with a diff if a screen differs.
# Screens that show a time or a process ID differ by nature.
here=${0:A:h} skyroom=${0:A:h:h:h}/tools/sandbox app=${1:A}
name=${${app:t}%.app}
shift
out=$(mktemp -d)
for way in full picked; do
  full=() profile=ax-same-$way
  [[ $way == full ]] && full=(SCRIPT_AX_FULL=1)
  env $full $skyroom run --headless --mute -p $profile $app "$@" >$out/$way.log 2>&1 &
  until $skyroom eval $name -p $profile true >/dev/null 2>&1; do
    kill -0 $! 2>/dev/null || { cat $out/$way.log; exit 2; }
    sleep 0.2
  done
  sleep 3
  $skyroom eval $name -p $profile -f ${SCREENS:-$here/screens.js} >$out/$way
  $skyroom quit $name -p $profile
done
diff -U2 $out/full $out/picked
same=$?
print "$name: $(grep -c '^== ' $out/picked) screens, $(grep -vc '^== ' $out/picked) lines, $( ((same)) && print DIFFERENT || print the same )"
rm -r $out
exit $same
