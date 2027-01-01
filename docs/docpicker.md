# File pickers

`UIDocumentPickerViewController`, and SwiftUI's `fileImporter` and `fileExporter`, choose with the Mac's panels or with `skyroom
pick`. On iOS the picker is a shell: its UI is an extension that PlugInKit finds, which copies files and calls
`-documentBrowser:didPickDocumentURLs:`. Here nothing finds the extension, and the sheet stays empty.

## SkyRoom's version

- The docpicker module gives the picker a plain empty sheet and asks the server to choose (`com.tabonx.skyroom.docpicker`). Then it does
  the extension's work: imports are copied into `tmp/<bundle id>-Inbox`, exports copied or moved. The URLs go to the picker's own
  method, so UIKit tells the delegate.
- Types that conform to `public.directory` but not to `com.apple.package` choose folders. For the app's own types and for
  dynamic ones the panel allows their filename extensions.
- Several files are exported into a folder, under numbered names if one is taken. Only the save panel for one file asks before it
  replaces.
- A confined app gets sandbox extensions with the paths.

## Who answers

1. `skyroom pick` that waits for it. It also answers a picker whose panel is up. Paths that don't fit fail, and the picker carries
   on.
2. The files of `run --pick`: the first that fits, all if the picker takes several. A save picker writes into the first folder.
3. Nobody, if the app has no window or is an agent's that no person has taken over. The picker waits.
4. The Mac's panel, on the app's window.

## The document browser

`UIDocumentBrowserViewController` and `DocumentGroup` wait for the same extension's UI, and a document app stays blank without it.
`docbrowser.m` puts a list of the app's Documents in its place. **Browse** there is a document picker.

## macOS apps

`NSOpenPanel` and `NSSavePanel`, on which SwiftUI and `NSDocument` build, are windows of a service that the app can't reach
([macos.md](macos.md)). `panels.m` puts a small window in their place, with the app's message and accessory view and a Cancel button. It
asks the server through the app's port (`SR_MSG_PICK`), and the same three answer: `skyroom pick`, `run --pick`, or nobody.

- A chosen file comes with sandbox extensions for itself and for its folder. AppKit saves no document into a folder that it can't
  write, and ImageIO and SQLite write files beside theirs.
- A closed folder, such as Documents, and one that holds it, such as the user's home, get none. A file chosen right in Documents can be
  written, but AppKit saves no document there.
- `-startAccessingSecurityScopedResource` returns YES, as after a real panel. A bookmark with a security scope can't be made: a service
  does that, and the app can't reach it. One without works.
- The panel's delegate isn't asked whether a file is allowed. An app shows one panel at a time.

## macOS

macOS runs the panels in a service that checks the app against its bundle on disk. It turns away a SkyRoom whose bundle was
replaced since it started. The server notices and says to reopen SkyRoom.

## Not supported

- File providers. The panel shows the Mac's file system.
- In the browser: recent and shared files, tags, thumbnails, search, deleting, `customActions`.
- `shouldShowFileExtensions` and managed-content restrictions.
