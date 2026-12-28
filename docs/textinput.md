# Text

The textinput module puts text into the focused `UITextInput` as the system keyboard does. `fill` and `type` of scripts go through
it, and what the Mac's input methods type in the window: any layout, dead keys, marked text with a candidate window.

## An edit

- **The text input** is the keyboard's input delegate, else the key window's first responder: a `UITextField`, also behind
  SwiftUI's, a `UITextView`, or `WKContentView`.
- **It is asked first** with the keyboard's own `-[UIKeyboardImpl callShouldInsertText:]`, which reaches
  `textField:shouldChangeCharactersInRange:replacementString:`. UITextInput's `shouldChangeTextInRange:replacementText:` doesn't
  reach the delegate.
- **The keyboard is told:** each edit goes between `textWillChange:` and `textDidChange:` to the `inputDelegate`, so it reads the
  text again.
- **Replacing all** selects the whole document and inserts over it. A text input that only takes key input is cleared with
  `deleteBackward`.
- **Marked text** is set with `setAttributedMarkedText:selectedRange:`, underlined throughout. With `setMarkedText:` a web view
  keeps the underline of the first update. Only the commit is offered to the delegate.

## Keys and text in order

Keys are queued by UIKit and handled later, text goes in at once. So text waits in `SRHIDAfterKeys` until
`_handleKeyHIDEvent:usingSyntheticEvent:` has returned for each key sent before it, and keys sent after it wait for the text.
UIKit drops keys when no window has focus. Those are forgotten after a second in which the main thread was free.

## The window

The window's view is an `NSTextInputClient`. The app tells it whether a text input has focus and where its caret or marked text is
(`SR_MSG_TEXT_STATE`), for the candidate window.

- While a text input has focus, keys without ⌘ or ⌃ go to the Mac's input source. What it types goes to the app's input port as
  text, in order with the keys.
- A key it doesn't type with (`doCommandBySelector:`), such as an arrow or Return, goes to the app as a key. Its key up is sent
  only if its key down was.
- Everything else goes as keys ([hid.md](hid.md#keys)).

The window side has no check, try it by hand with Pinyin or Japanese.

## Not supported

- `pressesBegan` for keys that type text: the input method can't know beforehand whether a key will.
- Input methods that read the text around the marked text, such as Japanese reconversion.
- A candidate window at the part being converted. It is at the first line of the marked text.
