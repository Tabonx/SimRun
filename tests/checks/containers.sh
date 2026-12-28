#!/bin/zsh -f
# check: own-server slow
# check: covers=src/host/simrund/device/containers,src/sim/shims/containermanagerd/,src/sim/shims/app/container/
# check: covers=src/sim/common/groups,src/host/simrund/server/devices.m
# check: covers=tests/containers/
# Apps' data outlives containermanagerd, which deletes containers it has no record of whenever it starts unless
# containermanagerd.dylib is loaded into it (docs/simns.md): the data of an app that never ran here, and that of the app
# that starts containermanagerd, also after containermanagerd was killed.
fail() { echo "FAIL $1"; exit 1; }
apps=$SIMRUN_DATA/Containers/Data/Application
bystander=$apps/com.example.bystander/Documents/precious.txt
mkdir -p ${bystander:h} && echo precious > $bystander

daemon() { ps -axEww -o pid=,command= | grep "SIMRUN_DATA=$SIMRUN_DATA " | awk '$2 ~ /\/containermanagerd$/ || /RuntimeRoot\/usr\/libexec\/containermanagerd / {print $1; exit}'; }
intact() {
  [[ $(cat $bystander) == precious ]] || fail "$1: another app's data is gone"
  [[ $(cat $apps/containertest/Documents/containertest.txt) == $text ]] || fail "$1: the app's own data is gone"
  echo "ok   $1: data intact"
}
text=first-$$
simrun run $TESTS/containertest write $text || fail "write"
old=$(daemon)
[[ -n $old ]] || fail "containermanagerd didn't run, so this checked nothing"
intact "containermanagerd started (pid $old)"
simrun run $TESTS/containertest read $text || fail "read"

kill -9 $old
simrun run $TESTS/containertest read $text || fail "read after containermanagerd was killed"
new=$(daemon)
[[ -n $new && $new != $old ]] || fail "containermanagerd didn't come back"
intact "containermanagerd restarted (pid $new)"

simrun stop
simrun run $TESTS/containertest read $text || fail "read after SimRun was restarted"
intact "SimRun restarted"

# two apps share a group in their default profiles, a named profile has its own
other=$SIMRUN_DATA/neighbour
cp $TESTS/containertest $other
simrun run $other read $text | grep -q "^ok .*/AppGroup/.*/containertest.txt" || fail "another app doesn't read the group's file"
simrun run -p own $TESTS/containertest write own || fail "write in a profile"
simrun run -p own $TESTS/containertest read own || fail "read in a profile"
simrun run $TESTS/containertest read $text || fail "a profile wrote into the default one's group"

# SpringBoard and those it works with take their own app's container, whichever way they ask for it
print '{"CFBundleIdentifier": "dev.simrun.containertest", "Container": "/tmp/own", "_LSBundlePlugins": {}}' | plutil -convert binary1 -o $TMP/app.plist -
SIMRUN_SHELL_APP=$TMP/app.plist simrun run $TESTS/containertest record /tmp/own || fail "a record's container"

# each runtime runs its own containermanagerd over the same data, at once
for build in $(simrun runtimes | sed -nE 's/.* iOS [0-9.]+ \(([^)]+)\).*/\1/p'); do
  simrun run -r $build $TESTS/containertest read $text || fail "read on $build, with containermanagerd of other runtimes running"
done
