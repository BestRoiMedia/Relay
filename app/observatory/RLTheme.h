#pragma once

#import <Cocoa/Cocoa.h>

// Relay graphite theme palette and native typography
NS_ASSUME_NONNULL_BEGIN

@interface RLTheme : NSObject

+ (NSColor *)shellBackground;         // #171C23
+ (NSColor *)editorBackground;        // #141920
+ (NSColor *)sidebarBackground;       // #1A2028
+ (NSColor *)titlebarBackground;      // #252B33
+ (NSColor *)observatoryBackground;   // #1A222A
+ (NSColor *)mapBackground;           // #142127
+ (NSColor *)summaryBackground;       // #1B292C
+ (NSColor *)footerBackground;        // #1D242C
+ (NSColor *)raisedSurface;           // #252E37
+ (NSColor *)tabBarBackground;        // #1B2128
+ (NSColor *)activeRowBackground;     // #2A373C
+ (NSColor *)companionBackground;     // #19232B
+ (NSColor *)companionHeader;         // #25323A

+ (NSColor *)separatorColor;          // #333D47
+ (NSColor *)subtleSeparatorColor;    // #262E39
+ (NSColor *)controlBorderColor;      // #4B5E66

+ (NSColor *)primaryText;             // #E4ECEF
+ (NSColor *)editorBodyText;          // #DEE8ED
+ (NSColor *)mutedText;               // #A8B6C2
+ (NSColor *)quietText;               // #94A4B1
+ (NSColor *)lineNumberText;          // #8997A7
+ (NSColor *)activeFileText;          // #C2F0DF

+ (NSColor *)mintAccent;              // #9CE4CB
+ (NSColor *)keywordColor;            // #C9B0F1 (lilac)
+ (NSColor *)typeColor;               // #98CFDD
+ (NSColor *)functionColor;           // #F1CA8C
+ (NSColor *)goldBadgeColor;          // #EDC38A
+ (NSColor *)commentColor;            // #96A5B1
+ (NSColor *)stringColor;             // #9CE4CB
+ (NSColor *)markdownBadgeColor;      // #9FBCD5
+ (NSColor *)errorColor;              // #FF766C
+ (NSColor *)warningColor;            // #ECC466

+ (NSFont *)uiFontOfSize:(CGFloat)size weight:(NSFontWeight)weight;
+ (NSFont *)monoFontOfSize:(CGFloat)size weight:(NSFontWeight)weight;
+ (NSFont *)editorFont;

@end

NS_ASSUME_NONNULL_END
