// template_proto.h: a launch template and SkyRoom (Mach messages; docs/launch.md). A template is a process of the app that has
// stopped right after dyld loaded it, before any code of the app's or of a framework's has run. Each launch is a fork of it.
//
// SkyRoom spawns it with SR_TEMPLATE_VARIABLE set, template.dylib first in DYLD_INSERT_LIBRARIES, and its own port in
// mach_ports_lookup()[0]. The template answers there with SR_MSG_TEMPLATE_READY, or exits if it can't be forked.
#pragma once
#include <mach/mach.h>
#define SR_TEMPLATE_VARIABLE "SKYROOM_TEMPLATE"
enum { SR_MSG_TEMPLATE_READY = 0x5352100, SR_MSG_TEMPLATE_LAUNCH, SR_MSG_TEMPLATE_LAUNCHED, SR_MSG_TEMPLATE_EXIT, SR_MSG_TEMPLATE_PORTS };

// template -> SkyRoom: where to send launches, and the files it was loaded from but for the runtime's shared cache
// (paths, each ending in NUL).
typedef struct {
  mach_msg_header_t h;
  mach_msg_body_t b;
  mach_msg_port_descriptor_t commands;
  mach_msg_ool_descriptor_t files;
} sr_template_ready_msg_t;

// SkyRoom -> template: fork. `strings` has argc arguments, envc NAME=value and the working directory, each ending in NUL. The
// app gets the session's port in mach_ports_lookup()[0], `bootstrap` as its launchd, and fds (fileports) as its stdio.
// argc must be the template's own: it is on its way to main() in dyld. The answer is an sr_template_app_msg_t.
typedef struct {
  mach_msg_header_t h;
  mach_msg_body_t b;
  mach_msg_port_descriptor_t session, bootstrap, fds[3];
  mach_msg_ool_descriptor_t strings;
  uint32_t argc, envc;
} sr_template_launch_msg_t;

// template -> SkyRoom. SR_MSG_TEMPLATE_LAUNCHED: the app's pid, or 0 and an errno. SR_MSG_TEMPLATE_EXIT: it has exited, with its
// raw wait(2) status.
typedef struct {
  mach_msg_header_t h;
  int32_t pid, status;
} sr_template_app_msg_t;
