# Motion

On an Apple silicon MacBook, `CMMotionManager` gets the Mac's own sensors, and the phone is the Mac's screen: in portrait, leaning
back as far as the lid is open. On other Macs the sensors are unavailable, as in the Simulator. `MOTION_POSE=upright` keeps the
phone at 90° whatever the lid, `flat` lays it on the desk.

| Do this to the MacBook | The phone |
|---|---|
| leave it, the lid open θ | gravity (0, −sin θ, cos θ) |
| open or close the lid | turns about its x |
| lift its right side | turns about its z |
| lift the hinge side | leans its top towards you |
| turn it on the desk | turns with you |

`build/bin/skyroom run --headless build/tests/motiontest watch 30` shows the values.

## The sensors

They are in the base, behind the always-on processor, and macOS has no API for them. They are HID devices of AppleSPU's:

| | Usage page, usage | Report |
|---|---|---|
| Accelerometer | `0xFF00`, 3 | 22 bytes: x, y, z at offsets 6, 10, 14, little-endian 16.16 fixed point, in g |
| Gyroscope | `0xFF00`, 9 | the same, in degrees per second |
| Lid angle | `0x20`, `0x8A` | report 1, 3 bytes: the ID, then whole degrees in 9 bits |

- **Match the transport too** (`"SPU"`): the internal keyboard has a `0xFF00`/3 collection of its own.
- The axes are right-handed: x to the right, y towards the hinge, z out of the keyboard. Flat on a desk the accelerometer reads
  (0, 0, −1).
- They run while their `AppleSPUHIDDriver`'s `ReportInterval` in µs isn't 0. It is 0 at boot and doesn't read back. Setting it
  needs neither root nor an entitlement, but the App Sandbox refuses it.
- The lid reports once a second, or ten times with any interval. In a quick swing the angle moves up to 13° between readings.
- The sensors also post `IOHIDEvent`s, but only to entitled clients (`motionRestrictedService`). Others see the services and get
  no events.

## SkyRoom's version

- **The server** (`sim2host/motionhost.m`) runs the sensors at 100 Hz while any app wants them. It starts them again if they go
  quiet, as another reader may stop them.
- **The app** (`app/motion/motion.m`) replaces the methods of `CMMotionManager`. Samples are made with CoreMotion's own
  initializers. Their type encodings are checked first, and a runtime where they differ gets no sensors rather than garbage.
  `initWithRotationRate:` takes degrees per second. iOS 27 added two floats to `CMDeviceMotion`'s, for predicted attitude.
- **Device motion** is Mahony's complementary filter, in the base's frame. While the Mac is still it learns the gyro's bias and
  the accelerometer's gain, as a MacBook's reads about 2 % short.
- An attitude is turned so that the device's x lies along the frame's x when updates start. An upright phone is at pitch 90°,
  where `roll` and `yaw` swing between opposite values, as on an iPhone.
- **The pose** turns every sample from the base to the screen, by π − θ about the hinge. The gyro doesn't see the lid move, so the
  lid's rate is added. The screen follows the lid 0.12 s behind, on straight lines between readings.

## Not supported

- A magnetometer, so no heading and no north. Asking for a north-referenced attitude starts nothing.
- `UIDevice.orientation`, rotation and shake don't follow the Mac. Neither do the altimeter, pedometer, activity and headphone
  motion.
- Scripts can't give an app a tilt.
- SkyRoom turns the sensors off when no app uses them, also if another program had them on.
