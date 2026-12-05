#import <Cocoa/Cocoa.h>
#import "RLAppDelegate.h"

int main(int argc, const char *argv[]) {
    (void)argc;
    (void)argv;
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        RLAppDelegate *delegate = [[RLAppDelegate alloc] init];
        app.delegate = delegate;
        [app run];
        return 0;
    }
}
