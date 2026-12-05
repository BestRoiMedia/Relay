#import "RLTheme.h"

namespace {

NSColor *ColorFromHex(uint32_t rgb, CGFloat alpha = 1.0) {
    CGFloat r = ((rgb >> 16) & 0xFF) / 255.0;
    CGFloat g = ((rgb >> 8) & 0xFF) / 255.0;
    CGFloat b = (rgb & 0xFF) / 255.0;
    return [NSColor colorWithSRGBRed:r green:g blue:b alpha:alpha];
}

} // namespace

@implementation RLTheme

+ (NSColor *)shellBackground        { return ColorFromHex(0x171C23); }
+ (NSColor *)editorBackground       { return ColorFromHex(0x141920); }
+ (NSColor *)sidebarBackground      { return ColorFromHex(0x1A2028); }
+ (NSColor *)titlebarBackground     { return ColorFromHex(0x252B33); }
+ (NSColor *)observatoryBackground  { return ColorFromHex(0x1A222A); }
+ (NSColor *)mapBackground          { return ColorFromHex(0x142127); }
+ (NSColor *)summaryBackground      { return ColorFromHex(0x1B292C); }
+ (NSColor *)footerBackground       { return ColorFromHex(0x1D242C); }
+ (NSColor *)raisedSurface          { return ColorFromHex(0x252E37); }
+ (NSColor *)tabBarBackground       { return ColorFromHex(0x1B2128); }
+ (NSColor *)activeRowBackground    { return ColorFromHex(0x2A373C); }
+ (NSColor *)companionBackground    { return ColorFromHex(0x19232B); }
+ (NSColor *)companionHeader        { return ColorFromHex(0x25323A); }

+ (NSColor *)separatorColor         { return ColorFromHex(0x333D47); }
+ (NSColor *)subtleSeparatorColor   { return ColorFromHex(0x262E39); }
+ (NSColor *)controlBorderColor     { return ColorFromHex(0x4B5E66); }

+ (NSColor *)primaryText            { return ColorFromHex(0xE4ECEF); }
+ (NSColor *)editorBodyText         { return ColorFromHex(0xDEE8ED); }
+ (NSColor *)mutedText              { return ColorFromHex(0xA8B6C2); }
+ (NSColor *)quietText              { return ColorFromHex(0x94A4B1); }
+ (NSColor *)lineNumberText         { return ColorFromHex(0x8997A7); }
+ (NSColor *)activeFileText         { return ColorFromHex(0xC2F0DF); }

+ (NSColor *)mintAccent             { return ColorFromHex(0x9CE4CB); }
+ (NSColor *)keywordColor           { return ColorFromHex(0xC9B0F1); }
+ (NSColor *)typeColor              { return ColorFromHex(0x98CFDD); }
+ (NSColor *)functionColor          { return ColorFromHex(0xF1CA8C); }
+ (NSColor *)goldBadgeColor         { return ColorFromHex(0xEDC38A); }
+ (NSColor *)commentColor           { return ColorFromHex(0x96A5B1); }
+ (NSColor *)stringColor            { return ColorFromHex(0x9CE4CB); }
+ (NSColor *)markdownBadgeColor     { return ColorFromHex(0x9FBCD5); }
+ (NSColor *)errorColor             { return ColorFromHex(0xFF766C); }
+ (NSColor *)warningColor           { return ColorFromHex(0xECC466); }

+ (NSFont *)uiFontOfSize:(CGFloat)size weight:(NSFontWeight)weight {
    return [NSFont systemFontOfSize:size weight:weight];
}

+ (NSFont *)monoFontOfSize:(CGFloat)size weight:(NSFontWeight)weight {
    NSFont *sfMono = [NSFont monospacedSystemFontOfSize:size weight:weight];
    return sfMono ?: [NSFont userFixedPitchFontOfSize:size];
}

+ (NSFont *)editorFont {
    return [self monoFontOfSize:12.0 weight:NSFontWeightRegular];
}

@end
