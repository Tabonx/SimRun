// turn — turns a Simulator device, as Device > Orientation in the Simulator does; simctl has no command for it.
//   xcrun simctl spawn <device> build/tests/turn portrait|portrait-upside-down|landscape-left|landscape-right
// Sends SpringBoard the GraphicsServices event a host sends: the layout is FBSimulatorPurpleHID's, facebook/idb.
#import <Foundation/Foundation.h>
#import <mach/mach.h>

extern mach_port_t bootstrap_port;
extern kern_return_t bootstrap_look_up(mach_port_t bootstrap, const char *name, mach_port_t *port);
extern const char *bootstrap_strerror(kern_return_t kr);

#define EVENT_MESSAGE 0x7b
#define EVENT_FROM_HOST 0x20000
#define EVENT_ORIENTATION_CHANGED 50

typedef struct {
  mach_msg_header_t h;
  uint32_t type;
  uint8_t unused[0x48 - 0x18 - 4];
  uint32_t info_size, orientation;
  uint8_t padding[112 - 0x50];
} orientation_msg_t;
_Static_assert(offsetof(orientation_msg_t, type) == 0x18 && offsetof(orientation_msg_t, orientation) == 0x4c, "layout");

int main(int argc, char **argv) {
  NSArray *names = @[ @"portrait", @"portrait-upside-down", @"landscape-left", @"landscape-right" ];
  NSUInteger i = argc == 2 ? [names indexOfObject:@(argv[1])] : NSNotFound;
  if (i == NSNotFound) {
    fprintf(stderr, "usage: turn portrait|portrait-upside-down|landscape-left|landscape-right\n");
    return 2;
  }
  mach_port_t port = MACH_PORT_NULL;
  kern_return_t kr = bootstrap_look_up(bootstrap_port, "PurpleWorkspacePort", &port);
  if (kr != KERN_SUCCESS) {
    fprintf(stderr, "turn: no PurpleWorkspacePort: %s\n", bootstrap_strerror(kr));
    return 1;
  }
  orientation_msg_t m = {
    .h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0), .msgh_size = 108, .msgh_remote_port = port, .msgh_id = EVENT_MESSAGE },
    .type = EVENT_ORIENTATION_CHANGED | EVENT_FROM_HOST, .info_size = 4, .orientation = (uint32_t)i + 1,   // UIDeviceOrientation
  };
  kr = mach_msg(&m.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, 108, 0, 0, 2000, 0);
  if (kr != KERN_SUCCESS) {
    fprintf(stderr, "turn: %s\n", mach_error_string(kr));
    return 1;
  }
  return 0;
}
