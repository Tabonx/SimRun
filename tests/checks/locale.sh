#!/bin/zsh -f
# check: covers=src/sim/shims/app/locale/,src/sim/shims/app/settings/language
# The app's language and region are the Mac's, and Chinese and Japanese text has glyphs.
want=$(defaults read -g AppleLocale)
got=$(skyroom run -p $PROFILE $TESTS/loctest) || exit 1
print -r -- $got
[[ $(print -r -- $got | awk '/^currentLocale/ {print $2}') == ${want%%@*}* ]] || { echo "FAIL the Mac's locale is $want"; exit 1; }
glyphs=$(print -r -- $got | grep '^glyph') && ! print -r -- $glyphs | grep -q '^glyph *0 ' || { echo "FAIL text without glyphs"; exit 1; }
