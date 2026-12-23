#!/bin/zsh -f
# The app's language and region are the Mac's.
want=$(defaults read -g AppleLocale)
got=$(simrun run -p $PROFILE $TESTS/loctest) || exit 1
print -r -- $got
[[ $(print -r -- $got | awk '/^currentLocale/ {print $2}') == ${want%%@*}* ]] || { echo "FAIL the Mac's locale is $want"; exit 1; }
