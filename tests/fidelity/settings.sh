#!/bin/zsh
# settings.sh — what skyroom set switches in a running app (docs/reference.md), and what it refuses: runs Showcase through
# tools/sandbox and checks what the app itself sees. Exits 1 at the first check that fails. Needs `make core` and
# `make showcase`.
cd "${0:A:h}/../.." || exit 2
skyroom=tools/sandbox profile=settings-$$
cleanup() { $skyroom quit Showcase -p $profile >/dev/null 2>&1; }
trap cleanup EXIT
fail() { echo "FAIL $*"; exit 1; }
js() { $skyroom eval Showcase -p $profile "$1" </dev/null 2>&1; }
change() { $skyroom set Showcase -p $profile "$@" 2>&1; }
is() { local what=$1 want=$2 got=$3; [[ $got == ${~want} ]] || fail "$what: $got, not $want"; echo "ok  $what"; }
start() {
  $skyroom run --headless --mute -p $profile "$@" build/apps/Showcase.app >/dev/null 2>&1 &
  for i in {1..60}; do [[ $(js 'await app.waitForIdle(); app.screen().width' 2>/dev/null) == <-> ]] && return; sleep 0.5; done
  [[ $(js '1') == 1 ]] || fail "Showcase doesn't start"
}
side='const s = app.screen(); return s.width > s.height ? "landscape" : "portrait"'
trait() { js "return objc.send(objc.send(objc.send('UIScreen', 'mainScreen'), 'traitCollection'), '$1')"; }
key="app.getByRole('key', { name: 'q', exact: true })"
type_qp="for (const name of ['q', 'p']) { await app.getByRole('key', { name, exact: true }).tap(); }
  return await app.getByRole('textbox').first().value()"

start --set appearance=dark --set orientation=landscape-left
is "starts dark" 2 "$(js "return objc.send(objc.send(objc.send(objc.send(objc.send('UIApplication', 'sharedApplication'), 'windows'), 'firstObject'), 'traitCollection'), 'userInterfaceStyle')")"
is "starts turned" landscape "$(js "$side")"
js "await app.getByText('Keyboard').tap()" >/dev/null
is "a tap lands in landscape" true "$(js "return (await app.snapshot()).includes('Type something')")"
js "await app.getByRole('textbox').first().tap()" >/dev/null
is "has no on-screen keyboard: the Mac's is attached" false "$(js "await app.waitForIdle(); return await $key.isVisible()")"
change keyboard=software
is "brings it up" up "$(js "await $key.waitFor(); return 'up'")"
is "types on it in landscape" qp "$(js "$type_qp")"
change orientation=portrait
is "types on it in portrait" qpqp "$(js "$type_qp")"
change keyboard=hardware
is "puts it away" away "$(js "await $key.waitFor({ state: 'hidden' }); return 'away'")"
is "turns back" portrait "$(js "$side")"
change orientation=portrait-upside-down
is "stays upright: an iPhone app doesn't support upside down" portrait "$(js "$side")"

is "takes a text size" "" "$(change text-size=accessibility3)"
is "lists what is set" "*text-size=accessibility3*" "$(change)"
is "refuses an unknown setting" "*no setting colour*" "$(change colour=red)"
is "refuses an unknown value" "*appearance can't be blue*" "$(change appearance=blue)"
is "refuses a number out of range" "*battery-level can't be 101*" "$(change battery-level=101)"
is "refuses a time that isn't one" "*time can't be 24:00*" "$(change time=24:00)"
is "refuses a locale iOS doesn't have" "*locale can't be xx_YY*" "$(change locale=xx_YY)"
is "refuses what isn't <setting>=<value>" "*isn't <setting>=<value>*" "$(change dark)"
is "changes nothing if one is wrong" "*text-size can't be huge*" "$(change time=9:41 text-size=huge)"
[[ $(change) == *time=* ]] && fail "a refused change left the time set"

locale="return objc.send(objc.send('NSLocale', 'currentLocale'), 'localeIdentifier')"
is "starts again in another language" "" "$(change locale=ar_EG layout-direction=rtl)"
is "has its locale" ar_EG "$(js "$locale")"
is "and its writing direction" 1 "$(js "return objc.send(objc.send('UIApplication', 'sharedApplication'), 'userInterfaceLayoutDirection')")"
is "and the settings it had" "*text-size=accessibility3*" "$(change)"
is "undoes them" "" "$(change locale=default layout-direction=default text-size=default)"
[[ $(js "$locale") == ar_EG ]] && fail "the locale stayed"

$skyroom quit Showcase -p $profile
is "doesn't start with a wrong setting" "*no setting colour*" \
  "$($skyroom run --headless --mute -p $profile --set colour=red build/apps/Showcase.app 2>&1)"
echo "all ok"
