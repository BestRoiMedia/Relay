#pragma once

#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

@interface RLConflictBannerView : NSView

@property (nonatomic, copy, nullable) void (^onCompare)(void);
@property (nonatomic, copy, nullable) void (^onReloadFromDisk)(void);
@property (nonatomic, copy, nullable) void (^onSaveACopy)(void);
@property (nonatomic, copy, nullable) void (^onKeepMine)(void);

- (void)setFileName:(NSString *)fileName;

@end

NS_ASSUME_NONNULL_END
