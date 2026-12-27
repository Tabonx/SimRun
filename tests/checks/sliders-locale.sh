#!/bin/zsh -f
# check: timeout=180
# fill() with a value as the snapshot prints it, in regions that group and divide numbers in other ways.
for locale year volume balance in cs_CZ '2 001' 12,5 '13 %' fr_FR '2 001' 12,5 '13 %' de_CH "2'001" 12.5 '13%' de_DE '2.001' 12,5 '13 %'; do
  simrun run --detach --headless --mute -p $PROFILE $APPS/SUI.app -sliders -AppleLocale $locale || exit 1
  simrun eval SUI -p $PROFILE "
    const slider = name => app.getByRole('slider', { name });
    await slider('Year').fill(\`$year\`, { timeout: 3000 });
    await expect(app.getByTestId('year')).toHaveText('2001');
    await slider('Volume').fill('$volume');
    await slider('Balance').fill('$balance');
    for (const [name, value] of [['Year', \`$year\`], ['Volume', '$volume'], ['Balance', '$balance']]) {
      expect(await app.snapshot()).toContain('\"' + name + '\" value=\"' + value + '\"');
    }
    const [volume, , balance] = (await app.getByTestId('values').text()).split(' ').map(v => parseFloat(v.replace(',', '.')));
    expect(Math.abs(volume - 12.5)).toBeLessThan(0.5);
    expect(Math.abs(balance + 74)).toBeLessThan(1.5);" || { print "FAIL in $locale"; exit 1 }
  simrun quit SUI -p $PROFILE
done
