#!/bin/zsh -f
# check: own-server timeout=900 needs=network parts=classes
# check: covers=KeyValueStore:src/sim/shims/app/system/icloud.m covers=Icons:src/sim/shims/app/system/icons.m covers=src/sim/shims/app/system/system
# check: covers=Intents:src/sim/shims/app/system/intents.m covers=NoIntents:src/sim/shims/app/system/intents.m
# check: covers=Lifecycle:src/sim/shims/app/system/lifecycle.m,src/sim/shims/app/system/services.m,src/sim/shims/app/scenes/scenes,include/protocol.h
# check: covers=SwiftUI:src/sim/shims/app/system/links.m covers=UIKit:src/sim/shims/app/system/links.m
# check: covers=Location:src/sim/shims/app/system/location.m,src/sim/shims/locationd/
# check: covers=Library:src/sim/shims/app/system/media.m,src/sim/shims/app/system/health.m,src/sim/shims/app/system/privacy.m,src/sim/shims/app/tcc/,src/sim/shims/tccd/
# check: covers=Apple:src/sim/simns/daemons.h
# check: covers=Calendars:src/sim/shims/app/system/events.m,src/sim/shims/app/system/privacy.m,src/sim/shims/app/tcc/,src/sim/shims/tccd/
# check: covers=Library:src/host/skyroomd/sim2host/privacyhost,include/privacy.h covers=Notifications:src/sim/shims/app/system/notifications.m
# check: covers=Settings:src/sim/shims/app/settings/ covers=StatusBar:src/sim/shims/app/statusbar/,src/host/skyroomd/device/environment
# check: covers=Purchases:src/sim/shims/app/system/store.m,src/sim/simstore/,src/sim/shims/storekitd/
# check: covers=BackgroundTasks:src/sim/shims/app/system/tasks.m covers=Web:src/sim/shims/app/webkit/,src/sim/shims/app/system/viewservices.m
# check: covers=Page:src/sim/shims/app/webkit/,src/script/web.m,src/sim/shims/app/script/axweb.m,src/script/js/web
# check: covers=WebInspector:src/sim/shims/webinspectord/ covers=Widgets:src/sim/shims/app/system/widgets.m,src/sim/shims/app/system/health.m,src/sim/shims/widgets/
# check: covers=WithoutWidgets:src/sim/shims/app/system/widgets.m covers=src/host/skyroom/system.m,src/host/skyroomd/server/system.m
# check: covers=Intents:src/sim/common/record.m,src/sim/shims/app/system/record.m covers=Widgets:src/sim/common/record.m,src/sim/shims/app/system/record.m
# check: covers=Location:src/sim/common/record.m,src/sim/shims/app/system/installed.m
# check: covers=SchemePurchases:src/sim/common/store.m,src/host/skyroomd/server/system.m covers=Purchases:src/sim/common/store.m,src/sim/common/record.m,src/sim/shims/app/system/installed.m
# check: covers=WebInspector:src/host/skyroomd/server/simns.m
# check: covers=tests/cli/skyroom.py
# What the system does for an app: links, notifications, tasks, widgets, purchases, places (docs/system.md).
exec python3 -m unittest discover -s $ROOT/tests/system "$@"
