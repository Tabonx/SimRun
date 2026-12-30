#!/bin/zsh -f
# check: own-server
# check: covers=src/sim/shims/app/audio/
# A muted app that plays nothing doesn't connect to the Mac's audio server, and one that plays is muted before it starts.
fail() { echo "FAIL $1"; exit 1; }
connected() { grep -q " $1 .*com.apple.audio.audiohald" $SKYROOMD_LOG; }
launch() {   # <app> [arguments]: its pid and its log
  AUDIO_VERBOSE=1 skyroom run -p $PROFILE --detach --json $APPS/$1.app "${@:2}" |
    python3 -c 'import json, sys; app = json.load(sys.stdin); print(app["pid"], app["log"])'
}
launch SUI | read -r pid log || fail "launch"
skyroom eval $pid 'await app.waitForIdle()' || fail "idle"
grep -q " $pid " $SKYROOMD_LOG || fail "the server's log doesn't say what the app looks up"
connected $pid && fail "a silent app is connected to the audio server"

python3 -c 'import sys, wave
with wave.open(sys.argv[1], "wb") as file:
    file.setparams((1, 2, 44100, 0, "NONE", ""))
    file.writeframes(bytes(441000))' $TMP/silence.wav
launch AudioPlayer $TMP/silence.wav | read -r pid log || fail "launch the player"
skyroom eval $pid 'await app.getByText("silence").first().tap(); await app.waitForIdle()' || fail "play"
connected $pid || fail "the player isn't connected to the audio server"
grep "muted (process inaudible)" $log || fail "the player isn't muted"
