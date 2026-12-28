#!/bin/sh
# make's SHELL (mk/common.mk): runs one command and writes what it said in one piece, after the command itself if it failed.
[ -z "$V" ] || printf '%s\n' "$2" >&2
said=$(/bin/sh -c "$2" 2>&1)
status=$?
if [ $status != 0 ]; then
  printf '%s\n' "$2" "$said"
elif [ -n "$said" ]; then
  # what codesign, actool and appintentsmetadataprocessor say when all is well
  printf '%s\n' "$said" | grep -v -e ': replacing existing signature$' -e ' appintentsmetadataprocessor\[' \
    -e '^/\* com\.apple\.actool\.compilation-results \*/$' -e "^$PWD/build/[^:]*\$"
fi
exit $status
