#!/bin/zsh -f
# check: timeout=240
# check: covers=tests/apps/,src/sim/shims/app/hid/,src/sim/shims/app/scenes/,src/sim/shims/app/backboard/,src/sim/shims/app/render/,src/sim/shims/template/
# check: covers=src/sim/simfb/,src/host/skyroomd/sim2host/gpuhost
# Every iPhone test app comes up and draws something, all of them side by side.
typeset -A runs
for app in $APPS/*.app; do
  name=${app:t:r}
  build=$(vtool -show-build $app/$name)
  [[ $build == *IOSSIMULATOR* ]] || continue
  min=$(awk '/minos/ {print int($2)}' <<< $build)
  (( min > ${RUNTIME_VERSION%%.*} )) && { echo "skip $name: needs iOS $min"; continue; }
  skyroom run -p $PROFILE $app > $TMP/$name.log 2>&1 &
  runs+=($name $!)
done
failed=0
for name run in ${(kv)runs}; do
  size=0
  for i in {1..300}; do
    kill -0 $run 2>/dev/null || break
    skyroom screenshot $name -p $PROFILE -o $TMP/$name.png >/dev/null 2>&1
    size=$(stat -f %z $TMP/$name.png 2>/dev/null || echo 0)
    (( size > 12000 )) && break   # one flat color compresses to almost nothing
    sleep 0.3
  done
  if (( size > 12000 )); then
    echo "ok   $name"
  else
    echo "FAIL $name: a screenshot of $size bytes"; tail -5 $TMP/$name.log; failed=1
  fi
  skyroom quit $name -p $PROFILE
  wait $run
done
exit $failed
