// hid — touches and keys for UIKit, as the IOHIDEvents backboardd would send, given to -[UIApplication _enqueueHIDEvent:]
// (docs/hid.md): touches.m, trackpad.m and keys.m. Here are the module's start and the receiver of the window's input.
// Env: HID_VERBOSE, HID_KB_SOURCE, and in backboard/keyboard.m HID_NO_FOCUS, HID_KEEP_REMOTE_KEYBOARDS.
#import "app.h"
#import "internal.h"
#include <mach/mach.h>
#include <pthread.h>
#include "backboard/backboard.h"
#include "protocol.h"
#include "scenes/scenes.h"
#include "textinput/textinput.h"

BOOL gHIDVerbose;

void SRHIDOnMain(dispatch_block_t b) {
  if (pthread_main_np()) {
    b();
  } else {
    dispatch_async(dispatch_get_main_queue(), b);
  }
}

// ---------------------------------------------------------------- viewer protocol receiver (viewer/protocol.h)
static mach_port_t gRecvPort;
static void SRHIDHandleInput(const sr_input_msg_t *m) {
  switch (m->kind) {
    case SR_IN_TOUCH_BEGAN:
      SRHIDTouch(SRHID_TOUCH_BEGAN, m->x, m->y);
      break;
    case SR_IN_TOUCH_MOVED:
      SRHIDTouch(SRHID_TOUCH_MOVED, m->x, m->y);
      break;
    case SR_IN_TOUCH_ENDED:
      SRHIDTouch(SRHID_TOUCH_ENDED, m->x, m->y);
      break;
    case SR_IN_KEY_DOWN:
    case SR_IN_KEY_UP:
      SRHIDKeyMac((uint16_t)m->keycode, m->kind == SR_IN_KEY_DOWN, m->modifiers);
      break;
    case SR_IN_TEXT: {
      NSString *t = [[NSString alloc] initWithBytes:m->text length:strnlen(m->text, sizeof m->text) encoding:NSUTF8StringEncoding];
      if (t.length) {
        SRHIDAfterKeys(^{
          SRTextInsert(t);
        });
      }
      break;
    }
    case SR_IN_SCROLL: {
      sr_scroll_payload_t d;
      memcpy(&d, m->text, sizeof d);
      SRHIDTrackpadScroll(m->x, m->y, d.dx, d.dy, (int)d.phase, (int)d.momentumPhase, d.timestamp);
      break;
    }
    case SR_IN_GESTURE: {
      sr_gesture_payload_t g;
      memcpy(&g, m->text, sizeof g);
      SRHIDTrackpadGesture((int)g.type, m->x, m->y, g.magnification, g.rotation, (int)g.phase);
      break;
    }
    case SR_IN_SMART_MAGNIFY:
      SRHIDDoubleTap(m->x, m->y);
      break;
    case SR_IN_RESIZE: {
      // resize the scene to the host view size in points
      if (m->x > 0 && m->y > 0) {
        SRScenesUpdate(m->x, m->y);
      }
      break;
    }
    default:
      VLOG("unknown input kind %u", m->kind);
  }
}
// The viewer-protocol receiver (protocol.h): a receive port sent with SR_MSG_HELLO to mach_ports_lookup()[SR_PORT_SLOT_HOST];
// SR_MSG_INPUT messages become the calls in hid.h.
static void SRHIDStartReceiver(void) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    mach_port_t host = SRSessionPort();
    if (!host) {
      VLOG("no host port: viewer receiver not started");
      return;
    }
    mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &gRecvPort);
    mach_port_insert_right(mach_task_self(), gRecvPort, gRecvPort, MACH_MSG_TYPE_MAKE_SEND);
    dispatch_queue_t q = dispatch_queue_create("com.tabonx.skyroom.hid.receiver", DISPATCH_QUEUE_SERIAL);
    dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_RECV, gRecvPort, 0, q);
    dispatch_source_set_event_handler(src, ^{
      union {
        mach_msg_header_t h;
        sr_input_msg_t in;
        sr_text_msg_t text;
        char buf[sizeof(sr_text_msg_t) + 256];
      } m;
      while (mach_msg(&m.h, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof m, gRecvPort, 0, MACH_PORT_NULL) == KERN_SUCCESS) {
        if (m.h.msgh_id == SR_MSG_INPUT && m.h.msgh_size >= sizeof(sr_input_msg_t)) {
          VLOG("viewer input kind=%u (%.1f,%.1f) key=0x%x mods=0x%x", m.in.kind, m.in.x, m.in.y, m.in.keycode, m.in.modifiers);
          SRHIDHandleInput(&m.in);
        } else if (m.h.msgh_id == SR_MSG_TEXT && m.h.msgh_size >= sizeof(sr_text_msg_t)) {
          // the window's input methods (textinput.md), after the keys sent before them
          uint32_t kind = m.text.kind;
          NSString *t = [[NSString alloc] initWithBytes:m.text.text length:strnlen(m.text.text, sizeof m.text.text) encoding:NSUTF8StringEncoding] ?: @"";
          NSRange sel = NSMakeRange(m.text.sel_location, m.text.sel_length);
          VLOG("viewer text kind=%u \"%s\" sel={%u,%u}", kind, t.UTF8String, m.text.sel_location, m.text.sel_length);
          SRHIDAfterKeys(^{
            SRTextFromWindow(kind, t, sel);
          });
        } else {
          mach_msg_destroy(&m.h);
        }
      }
    });
    dispatch_resume(src);
    (void)CFBridgingRetain(src);
    sr_port_msg_t h = {0};
    h.h.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0) | MACH_MSGH_BITS_COMPLEX;
    h.h.msgh_size = sizeof h;
    h.h.msgh_remote_port = host;
    h.h.msgh_id = SR_MSG_HELLO;
    h.b.msgh_descriptor_count = 1;
    h.port.name = gRecvPort;
    h.port.disposition = MACH_MSG_TYPE_MAKE_SEND;
    h.port.type = MACH_MSG_PORT_DESCRIPTOR;
    kern_return_t kr = mach_msg(&h.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof h, 0, MACH_PORT_NULL, 1000, MACH_PORT_NULL);
    VLOG("viewer input receiver (pid %d %s) on port 0x%x, SR_MSG_HELLO kr=0x%x", getpid(), getprogname(), gRecvPort, kr);
  });
}

void SRHIDStart(void) {
  gHIDVerbose = getenv("HID_VERBOSE") != NULL;
  // only in an .app: not in helper processes, nor in programs an app runs (they inherit DYLD_INSERT_LIBRARIES)
  if (![NSBundle.mainBundle.bundlePath hasSuffix:@".app"]) {
    return;
  }
  SRHIDTouchesStart();
  SRHIDKeysStart();
  SRBackBoardKeyboardStart();
  if (SRProcessRole() == SRRoleApp) {
    SRHIDStartReceiver();
  }
}
