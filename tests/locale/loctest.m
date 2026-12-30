// loctest — the locale, languages and time zone Foundation sees, what the formatters make of them, and the fonts that
// text in other scripts gets.
// Run with `skyroom run build/tests/loctest`: the result should match the Mac's language & region settings (and time zone).
#import <CoreText/CoreText.h>
#import <Foundation/Foundation.h>
#include <time.h>

int main(void) {
  @autoreleasepool {
    NSDate *d = [NSDate dateWithTimeIntervalSince1970:1760000000];   // 2025-10-09 08:53:20 UTC
    printf("currentLocale      %s\n", NSLocale.currentLocale.localeIdentifier.UTF8String);
    printf("autoupdatingLocale %s\n", NSLocale.autoupdatingCurrentLocale.localeIdentifier.UTF8String);
    printf("preferredLanguages %s\n", [NSLocale.preferredLanguages componentsJoinedByString:@","].UTF8String);
    printf("region             %s\n", [NSLocale.currentLocale objectForKey:NSLocaleCountryCode] ? [[NSLocale.currentLocale objectForKey:NSLocaleCountryCode] UTF8String] : "(nil)");
    printf("calendar           %s\n", NSCalendar.currentCalendar.calendarIdentifier.UTF8String);
    printf("firstWeekday       %lu\n", (unsigned long)NSCalendar.currentCalendar.firstWeekday);
    printf("systemTimeZone     %s\n", NSTimeZone.systemTimeZone.name.UTF8String);
    printf("localTimeZone      %s (%s)\n", NSTimeZone.localTimeZone.name.UTF8String, NSTimeZone.localTimeZone.abbreviation.UTF8String);
    time_t t = 1760000000;
    struct tm tm;
    localtime_r(&t, &tm);
    printf("localtime_r        %02d:%02d %s (TZ=%s)\n", tm.tm_hour, tm.tm_min, tm.tm_zone, getenv("TZ") ?: "(unset)");

    NSDateFormatter *f = [NSDateFormatter new];
    f.dateStyle = NSDateFormatterFullStyle;
    f.timeStyle = NSDateFormatterFullStyle;
    printf("full style         '%s'\n", [f stringFromDate:d].UTF8String);
    f.dateStyle = NSDateFormatterShortStyle;
    f.timeStyle = NSDateFormatterShortStyle;
    printf("short style        '%s'\n", [f stringFromDate:d].UTF8String);
    f.dateFormat = @"yyyy-MM-dd HH:mm zzz";
    printf("fixed format       '%s'\n", [f stringFromDate:d].UTF8String);
    printf("template           '%s'\n", [NSDateFormatter dateFormatFromTemplate:@"yMMMdjm" options:0 locale:NSLocale.currentLocale].UTF8String);
    NSNumberFormatter *n = [NSNumberFormatter new];
    n.numberStyle = NSNumberFormatterCurrencyStyle;
    printf("currency           '%s'\n", [n stringFromNumber:@1234.5].UTF8String);
    printf("description        '%s'\n", [d descriptionWithLocale:NSLocale.currentLocale].UTF8String);
    printf("measurement uses   %s\n", [[NSLocale.currentLocale objectForKey:NSLocaleUsesMetricSystem] boolValue] ? "metric" : "imperial");
    printf("relative           '%s'\n", [[NSRelativeDateTimeFormatter new] localizedStringForDate:[NSDate dateWithTimeIntervalSinceNow:-3600] relativeToDate:NSDate.date].UTF8String);
    CTFontRef system = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, 17, NULL);
    for (NSString *text in @[ @"简体中文", @"繁體中文", @"日本語のテキスト" ]) {
      NSAttributedString *styled = [[NSAttributedString alloc] initWithString:text attributes:@{ (id)kCTFontAttributeName: (__bridge id)system }];
      CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)styled);
      for (id run in (__bridge NSArray *)CTLineGetGlyphRuns(line)) {
        CTRunRef r = (__bridge CTRunRef)run;
        CTFontRef font = CFDictionaryGetValue(CTRunGetAttributes(r), kCTFontAttributeName);
        CGGlyph glyph = 0;
        CTRunGetGlyphs(r, CFRangeMake(0, 1), &glyph);
        printf("glyph              %d of %s in '%s'\n", glyph, [CFBridgingRelease(CTFontCopyPostScriptName(font)) UTF8String], text.UTF8String);
      }
      CFRelease(line);
    }
    CFRelease(system);
  }
  return 0;
}
