#!/bin/zsh -f
# check: own-server slow
# check: covers=src/host/skyroomd/inspector/conditions,src/host/skyroomd/inspector/conditionrows,src/host/skyroomd/server/conditions.m
# check: covers=src/host/skyroom/set.m,include/protocol.h
# check: covers=src/sim/shims/app/system/conditions.m
# What SkyRoom knows of the conditions an app runs under (server/requests.m `conditions`): the same as its commands have set, without
# waking it or counting as use.
fail() { echo "FAIL $1"; print -r -- ${now:-}; tail -20 $SKYROOMD_LOG; exit 1; }
cat > $TMP/ask.py <<'P'
import json, os, plistlib, socket, struct, sys
s = socket.socket(socket.AF_UNIX)
s.connect(os.environ['SKYROOMD_SOCKET'])
data = plistlib.dumps(json.loads(sys.argv[1]), fmt=plistlib.FMT_BINARY)
s.sendall(struct.pack('=I', len(data)) + data)
size = struct.unpack('=I', s.recv(4, socket.MSG_WAITALL))[0]
print(json.dumps(plistlib.loads(s.recv(size, socket.MSG_WAITALL)), default=str))
P
ask() { python3 $TMP/ask.py "{\"action\": \"$1\", \"instance\": \"Hello\", \"profile\": \"$2\"}"; }
has() {   # has <profile> <expression on the conditions d> <what>: a change comes a moment later
  for i in {1..50}; do
    now=$(ask conditions $1)
    python3 -c "import json, sys; d = json.loads(sys.argv[1]); sys.exit(not ($2))" $now && return
    sleep 0.1
  done
  fail $3
}
used() { python3 -c "import json, sys; print(next(i['lastUsed'] for i in json.loads(sys.argv[1])['instances'] if i['profile'] == 'one'))" "$(ask list one)"; }

skyroom run --detach --headless -p one --set appearance=dark --date 2026-01-31T09:30:00Z $APPS/Hello.app > /dev/null && skyroom run --detach --headless -p two $APPS/Hello.app > /dev/null || fail "launch"
has one 'd["settings"] == {"appearance": "dark"} and d["date"].startswith("2026-01-31 09:30") and d["state"] == "foreground"' "what it was launched with"
has two 'd["settings"] == {} and "date" not in d and "location" not in d and d["privacy"]["camera"] == "not asked"' "defaults"
skyroom set Hello -p one appearance=default bold-text=on && has one 'd["settings"] == {"bold-text": "on"}' "settings that a command has changed"
skyroom set Hello -p one locale=cs_CZ && has one 'd["settings"] == {"bold-text": "on", "locale": "cs_CZ"}' "settings after the app has started itself again"
skyroom privacy Hello -p one revoke camera && has one 'd["privacy"]["camera"] == "denied"' "a permission that a command has changed"
has two 'd["privacy"]["camera"] == "not asked"' "another profile's permission"
skyroom location Hello -p one set -33.8688,151.2093 && has two 'd["location"] == {"latitude": -33.8688, "longitude": 151.2093}' "the location, which is for all apps"
skyroom location Hello -p two clear && has one '"location" not in d' "a cleared location"
skyroom background Hello -p one && has one 'd["state"] == "background"' "an app in the background"
for i in {1..60}; do [[ $(ask list one) == *'"suspended": true'* ]] && break; sleep 0.5; done
before=$(used); sleep 1
has one 'd["state"] == "background" and d["settings"]["locale"] == "cs_CZ" and d["privacy"]["camera"] == "denied"' "a suspended app"
skyroom privacy Hello -p two grant location && has one 'd["privacy"]["location"] == "allowed"' "a permission that all profiles share"
skyroom privacy Hello -p two reset location && has one 'd["privacy"]["location"] == "not asked" and d["privacy"]["camera"] == "denied"' "the same, reset"
[[ $(ask list one) == *'"suspended": true'* ]] || fail "looking has woken it"
[[ $(used) == $before ]] || fail "looking counts as use"
skyroom lock Hello -p two && has two 'd["state"] == "locked"' "a locked app"
skyroom set Hello -p two locale=cs_CZ && has two 'd["state"] == "foreground" and d["settings"]["locale"] == "cs_CZ"' "an app that has started itself again while locked"
skyroom background Hello -p two && skyroom set Hello -p two locale=default && has two 'd["state"] == "foreground"' "the same in the background"
turns() { [[ $(skyroom set Hello -p $1 orientation=$2) == "$3" ]] || fail "set orientation=$2 of $1 doesn't say \"$3\""; }
skyroom run --detach --headless -p turns $APPS/Hello.app > /dev/null && skyroom run --detach --headless -p stays $APPS/Hello.app > /dev/null || fail "launch"
portrait=2 landscapes=24   # UIInterfaceOrientationMask; 0: what UIKit supports by default
window="const window = objc.send(objc.send(objc.send('UIApplication', 'sharedApplication'), 'windows'), 'firstObject');"
only() { print "$window objc.send(objc.send('NSUserDefaults', 'standardUserDefaults'), 'setInteger:forKey:', $1, 'orientations');
  objc.send(objc.send(window, 'rootViewController'), 'setNeedsUpdateOfSupportedInterfaceOrientations');"; }
skyroom eval Hello -p stays "$(only $portrait)" || fail "forbid landscape"
no="it doesn't support the orientation"
turns turns landscape-left "" && has turns 'd["stays"] == ""' "an app that turns"
turns turns portrait-upside-down "this app stays in landscape left: $no" && has turns 'd["stays"] == "landscape-left"' "an iPhone app upside down"
turns stays landscape-left "this app stays in portrait: $no" && has stays 'd["stays"] == "portrait"' "an app that doesn't turn"
turns stays default "" && has stays 'd["stays"] == ""' "the same held upright again"
[[ $(skyroom eval Hello -p stays "setTimeout(() => { $(only 0) }, 300); return await app.set({ orientation: 'landscape-right' })") == "" ]] || fail "an app that turns a moment later"
has stays 'd["stays"] == ""' "an app that has turned a moment later"
skyroom eval Hello -p stays "$window
  const wide = () => app.screen().width > app.screen().height;
  const ask = objc.send(objc.send('UIWindowSceneGeometryPreferencesIOS', 'alloc'), 'initWithInterfaceOrientations:', $portrait);
  objc.send(objc.send(window, 'windowScene'), 'requestGeometryUpdateWithPreferences:errorHandler:', ask, null);
  while (wide()) { await sleep(50); }
  await app.set({ orientation: 'landscape-right', appearance: 'dark' });
  if (wide()) { throw new Error('the same orientation set again has undone what the app asked for'); }
  { $(only $landscapes) }
  while (!wide()) { await sleep(50); }
  await sleep(1500);" || fail "an app that asks for portrait and then allows only landscape"
has stays 'd["stays"] == ""' "an app that has asked for an orientation of its own"
SCRIPT_DISABLE=1 skyroom run --detach --headless -p mute $APPS/Hello.app > /dev/null || fail "launch without scripts"
has mute 'd["settings"] == {} and "privacy" not in d' "an app that takes no commands"
