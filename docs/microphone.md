# Microphone

Apps record from the Mac's input device, from what the Mac plays, or from an audio file (`skyroom help run`: `--mic`), with
AudioQueue, RemoteIO, AVAudioEngine and AVAudioRecorder.

## How recording works in a Simulator process

Sim CoreAudio is a client of the Mac's coreaudiod. Everything that records ends in AudioToolbox, which runs the device with one IO
proc for the whole process (`AudioDeviceCreateIOProcID`). It starts when the audio session becomes active with a category that
records, not when the app starts to record.

The permission is tccd's. TCC.framework sends it a `service` and whether it is only a check (`preflight`, or a prompt policy of
2). The reply's `auth_value` is 0 denied, 1 not determined, 2 allowed.

## SkyRoom's version (`app/audio/mic.m`)

- The IO proc is wrapped: before AudioToolbox's runs, the input buffers are silenced while the app may not record, and overwritten
  with the file or the Mac's sound.
- **A file** is converted by ExtAudioFile to the device's rate and read on the IO thread, so a slow disk can make it glitch.
- **What the Mac plays** comes from a CoreAudio process tap that leaves the app out, read through a private aggregate device into
  a ring, about 30 ms behind. When the devices' clocks have drifted 100 ms apart it skips ahead. The tap is made once the app may
  record, as macOS would ask otherwise.
- **Starting over.** The device runs for as long as the session, so "the app starts to record" is seen above it: an input queue or
  an IO unit with input starts. `AVAudioEngine`'s `startHardwareAndReturnError:` is in the same image as `AudioOutputUnitStart`,
  which interposing can't catch, so that method is swapped.

## Permission

**SkyRoom's** is macOS's, for the microphone or for recording what the Mac plays (`kTCCServiceAudioCapture`, which has no API but
libTCC's `TCCAccessPreflight` and `TCCAccessRequest`). Apps ask for it over `com.tabonx.skyroom.privacy`. SkyRoom is signed ad hoc, so to
macOS each build is a new app, which has to be allowed again.

**The app's** is answered by the tcc module, through a listener in the app (`shims/tccd/server.m`):

| SkyRoom's permission for the source | The app's status | When the app asks |
|---|---|---|
| denied or restricted | denied | denied |
| not determined | not determined | SkyRoom asks macOS, and the answer is the user's |
| allowed, or a file, which needs none | not determined until it has asked | allowed |

An app of the system may have the permission by its entitlements, without asking (`docs/system.md`).

- The answer is in the container (`Library/SkyRoom/Permissions.plist`). Denials aren't kept, they follow SkyRoom's.
- An app that records without having asked is asked then, as on iOS, and records silence until then.
- An app without `NSMicrophoneUsageDescription` is denied with a message, where iOS would end it.
- `SKYROOMD_PERMISSIONS=microphone:denied` tests an app without a microphone.

## Not supported

- A Mac without an input device: nothing records, not even a file. The Mac shows its microphone in use in every mode, and may ask
  for it.
- An input device whose format isn't float32 isn't wrapped.
- Another source while the app runs. Two recorders at once share the file, each takes its part.
- `getUserMedia` in a web page should work and is untested.
