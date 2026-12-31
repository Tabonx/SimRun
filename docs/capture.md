# Capture

`skyroom help capture` has the options, the skill's [look.md](../skills/skyroom/reference/look.md) shows a use. This is what they
leave out.

- A state's fields are `args`, `openURL`, `waitFor`, `set` (below the command's settings) and `run`, a function or its source. A
  function alone is a `run`.
- The states file is evaluated twice: by `skyroom`, where there is no `app`, and in the app, so a `run` can use what stands around
  it.
- File names have only what varies. Two that would be the same, or differ only in case, are an error before anything is written.
  So are names that a sheet or the extra picture of a failed or changed state could take.
- Each picture is of a launch of its own, but for those of `--icons`, headless and muted, with 9:41 in the status bar of an iOS app. `--record`
  isn't taken: record a single run and replay it here.
- A state is taken once the screen has stood still for 300 ms, or after 10 s, which the output says.
- `--icons` takes the icons that Info.plist declares, all of them in one run of the app for each device and `--set`, one run after
  another and none twice. The app is allowed what it asks for, as an alert would dim the icons. `--against` then counts any
  difference of more than 4 of 255: a changed color can be that faint in the clear and tinted looks.
- `--size` resizes the front window once the app is usable, before the state's `run`. A size that the app doesn't take, or larger than
  the display, fails the state.
- `-j` is half the Mac's cores by default, 8 at most.
- A state that differs from `--against` or fails is taken once more from the same data, as an image may have come late. One that
  ran out of time isn't.
- A capture that is killed leaves `capture-…` profiles, which go after a week, or with `skyroom profiles delete MyApp 'capture-*'`.
- `skyroom-capture.html` needs the PNGs beside it. The earlier folder can go away.
- A missing earlier folder is exit status 2 before anything is written. A page that can't be written changes neither the result
  nor the status.
