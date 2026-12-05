#pragma once

#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

@interface RLFindBarView : NSView

@property (nonatomic, copy, nullable) void (^onQueryChanged)(NSString *query, BOOL caseSensitive);
@property (nonatomic, copy, nullable) void (^onFindNext)(void);
@property (nonatomic, copy, nullable) void (^onFindPrevious)(void);
@property (nonatomic, copy, nullable) void (^onClose)(void);

- (void)focusSearchField;
- (void)updateMatchStatus:(NSString *)statusText;
- (NSString *)currentQuery;
- (BOOL)isCaseSensitive;

@end

NS_ASSUME_NONNULL_END
