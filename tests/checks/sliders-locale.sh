#!/bin/zsh -f
# check: timeout=180 slow
# check: covers=src/sim/shims/app/script/js/slider.js
# fill() with a value as the snapshot prints it, in regions that group and divide numbers in other ways. The next year has
# the space or the apostrophe that the snapshot doesn't.
for locale year next volume balance in cs_CZ '2 001' $'2\u00a0002' 12,5 '13 %' fr_FR '2 001' $'2\u202f002' 12,5 '13 %' \
    de_CH "2'001" '2’002' 12.5 '13%' de_DE '2.001' 2.002 12,5 '13 %'; do
  skyroom run --detach --headless --mute -p $PROFILE $APPS/SUI.app -sliders -AppleLocale $locale || exit 1
  skyroom eval SUI -p $PROFILE "
    const slider = name => app.getByRole('slider', { name });
    for (const [value, year] of [['$next', '2002'], [\`$year\`, '2001'], ['$next AD', '2002'], [\`$year AD\`, '2001']]) {
      await slider('Year').fill(value, { timeout: 3000 });
      await expect(app.getByTestId('year')).toHaveText(year);
    }
    await slider('Volume').fill('$volume');
    await slider('Balance').fill('$balance');
    for (const [name, value] of [['Year', \`$year AD\`], ['Volume', '$volume'], ['Balance', '$balance']]) {
      expect(await app.snapshot()).toContain('\"' + name + '\" value=\"' + value + '\"');
    }
    const [volume, , balance] = (await app.getByTestId('values').text()).split(' ').map(v => parseFloat(v.replace(',', '.')));
    expect(Math.abs(volume - 12.5)).toBeLessThan(0.5);
    expect(Math.abs(balance + 74)).toBeLessThan(1.5);" || { print "FAIL in $locale"; exit 1 }
  skyroom quit SUI -p $PROFILE
done
