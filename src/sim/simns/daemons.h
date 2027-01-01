// skyroomd resolves the library names into SIMNS_DAEMON_INSERT. simns applies the same table to the runtime's plists.
#pragma once

enum {
  ShellOnly = 1,     // visible to SpringBoard and its helpers
  ShellClient = 2,   // a process launched beside SpringBoard, adopted by RunningBoard
  StopWhenIdle = 4,
  RuntimeHome = 8,   // shared by all profiles of one runtime
  ContainerOnly = 16,   // never shared: each container whose apps need it has its own
};

typedef struct {
  const char *label;
  const char *insert;   // dylib names, in load order
  unsigned flags;
  const char *home;     // relative to the container, unless RuntimeHome
  const char *service;  // publish only this service
  const char *hideFrom;
} daemon_spec_t;

static const daemon_spec_t kDaemons[] = {
  { "com.apple.notifyd" },
  { "com.apple.trustd" },
  { "com.apple.securityd", .flags = RuntimeHome, .home = "Library/SkyRoom/securityd" },
  { "com.apple.cfprefsd.xpc.daemon", "cfprefsd" },
  { "com.apple.cfprefsd.xpc.agent" },
  { "com.apple.containermanagerd", "containermanagerd" },
  { "com.apple.nsurlsessiond" },
  { "com.apple.geod", .hideFrom = "locationd" },   // locations work without loading 50 MB of maps
  { "com.apple.audio.systemsoundserver-simd", .flags = StopWhenIdle },
  { "com.apple.ids_simd" },
  { "com.apple.nanoregistryd" },
  { "com.apple.FileCoordination" },
  { "com.apple.locationd", "locationd" },
  { "com.apple.storekitd", "xpcservices:storekitd", .home = "Library/SkyRoom/StoreKit" },
  { "com.apple.contactsd", "tccd" },
  { "com.apple.assetsd", "tccd" },
  { "com.apple.calaccessd", "tccd", .flags = ContainerOnly, .home = "Library/SkyRoom/Calendar" },
  { "com.apple.remindd", "tccd", .flags = ContainerOnly, .home = "Library/SkyRoom/Reminders" },
  { "com.apple.financed", "tccd", .flags = ContainerOnly, .home = "Library/SkyRoom/Finance" },
  { "com.apple.StatusKitAgent", "tccd", .flags = ContainerOnly, .home = "Library/SkyRoom/StatusKit" },
  { "com.apple.webinspectord", "webinspectord" },
  { "com.apple.sharingd", "sharingd", .service = "com.apple.sharing.sharesheet" },   // every text field asks for another service
  { "com.apple.TextInput.kbd" },
  { "com.apple.configd_sim" },

  { "com.apple.lsd", "lsd", ShellOnly },
  { "com.apple.mobile.installd", .flags = ShellOnly },
  { "com.apple.runningboardd", .flags = ShellOnly | ShellClient },
  { "com.apple.containermanagerd.system", .flags = ShellOnly },
  { "com.apple.systemstatusd", .flags = ShellOnly },
  { "com.apple.iconservices.iconservicesagent", "xpcservices", ShellOnly },

  { "com.apple.SpringBoard", .flags = ShellClient },
  { "com.apple.tccd", .flags = ShellClient },
  { "com.apple.usernotificationsd", .flags = ShellClient },
  { "com.apple.liveactivitiesd", .flags = ShellClient },
  { "com.apple.chronod", .flags = ShellClient },
  { "com.apple.linkd", .flags = ShellClient },
  { 0 }
};
