#!/bin/zsh -f
# check: own-server slow
# check: covers=src/host/skyroomd/device/containers,src/sim/shims/containermanagerd/,src/sim/shims/app/container/
# check: covers=src/sim/common/groups,src/host/skyroomd/server/devices.m
# check: covers=tests/containers/,src/sim/simns/daemons.c
# Apps' data outlives containermanagerd, which deletes containers it has no record of whenever it starts unless
# containermanagerd.dylib is loaded into it (docs/simns.md): the data of an app that never ran here, and that of the app
# that starts containermanagerd, also after containermanagerd was killed.
fail() { echo "FAIL $1"; exit 1; }
apps=$SKYROOM_DATA/Containers/Data/Application
bystander=$apps/com.example.bystander/Documents/precious.txt
mkdir -p ${bystander:h} && echo precious > $bystander

daemon() { ps -axEww -o pid=,command= | grep "SKYROOM_DATA=$SKYROOM_DATA " | awk '$2 ~ /\/containermanagerd$/ || /RuntimeRoot\/usr\/libexec\/containermanagerd / {print $1; exit}'; }
intact() {
  [[ $(cat $bystander) == precious ]] || fail "$1: another app's data is gone"
  [[ $(cat $apps/containertest/Documents/containertest.txt) == $text ]] || fail "$1: the app's own data is gone"
  echo "ok   $1: data intact"
}
text=first-$$
skyroom run $TESTS/containertest write $text || fail "write"
old=$(daemon)
[[ -n $old ]] || fail "containermanagerd didn't run, so this checked nothing"
intact "containermanagerd started (pid $old)"
skyroom run $TESTS/containertest read $text || fail "read"

kill -9 $old
skyroom run $TESTS/containertest read $text || fail "read after containermanagerd was killed"
new=$(daemon)
[[ -n $new && $new != $old ]] || fail "containermanagerd didn't come back"
intact "containermanagerd restarted (pid $new)"

skyroom stop
skyroom run $TESTS/containertest read $text || fail "read after SkyRoom was restarted"
intact "SkyRoom restarted"

# two apps share a group in their default profiles, a named profile has its own
other=$SKYROOM_DATA/neighbour
cp $TESTS/containertest $other
skyroom run $other read $text | grep -q "^ok .*/AppGroup/.*/containertest.txt" || fail "another app doesn't read the group's file"
skyroom run -p own $TESTS/containertest write own || fail "write in a profile"
skyroom run -p own $TESTS/containertest read own || fail "read in a profile"
skyroom run $TESTS/containertest read $text || fail "a profile wrote into the default one's group"

# SpringBoard and those it works with take their own app's container, whichever way they ask for it
print '{"CFBundleIdentifier": "com.tabonx.skyroom.containertest", "Container": "/tmp/own", "_LSBundlePlugins": {}}' | plutil -convert binary1 -o $TMP/app.plist -
SKYROOM_SHELL_APP=$TMP/app.plist skyroom run $TESTS/containertest record /tmp/own || fail "a record's container"

# each runtime runs its own containermanagerd over the same data, at once
for build in $(skyroom runtimes | sed -nE 's/.* iOS [0-9.]+ \(([^)]+)\).*/\1/p'); do
  skyroom run -r $build $TESTS/containertest read $text || fail "read on $build, with containermanagerd of other runtimes running"
done
