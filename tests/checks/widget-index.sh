#!/bin/zsh -f
# check: own-server slow
# check: covers=src/sim/shims/linkd/,tests/apps/around/
# A widget with App Intents shows its own content, not a placeholder, when linkd needs seconds for its index, as on a busy Mac.
late() {   # linkd stands until it has been asked, then gets a fraction of the processor
  until template=$(pgrep -d, -P $server linkd) && linkd=$(pgrep -P $template linkd); do
    sleep 0.005
  done
  kill -STOP $linkd
  sleep 3
  for i in {1..12}; do
    kill -CONT $linkd
    sleep 0.005
    kill -STOP $linkd
    sleep 0.6
  done
  kill -CONT $linkd
}
set -e
skyroom run --detach -p $PROFILE --set springboard=on $APPS/Around.app
server=$(skyroom status --json | sed 's/.*"pid":\([0-9]*\).*/\1/')
late &
skyroom eval Around -p $PROFILE --timeout 120 "
  await system.background();
  await springboard.getByRole('element', { name: 'Around', exact: true }).longPress({ timeout: 60000 });
  await springboard.getByRole('button', { name: 'Small widget' }).tap();
  await expect(springboard.getByText('Cakes: 0', { exact: true })).toBeVisible({ timeout: 20000 });
"
wait
