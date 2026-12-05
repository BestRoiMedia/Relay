#import "RLTopologyCanvasView.h"
#import "RLTheme.h"

#import <QuartzCore/QuartzCore.h>
#include <algorithm>
#include <cmath>

namespace {

struct RenderedNode {
    relay::core::ActorState actor;
    NSPoint center;
    NSRect hitRect;
    BOOL isGroupedFinished = NO;
    int groupedCount = 0;
};

} // namespace

@interface RLTopologyCanvasView () {
    relay::core::SessionSnapshot _snapshot;
    std::vector<RenderedNode> _renderedNodes;
    CAShapeLayer *_pulseLayer;
    NSUInteger _animationStartCount;
    NSMutableArray<NSAccessibilityElement *> *_axElements;
}
@end

@implementation RLTopologyCanvasView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.wantsLayer = YES;
        self.layer.backgroundColor = [RLTheme mapBackground].CGColor;
        _axElements = [NSMutableArray array];

        _pulseLayer = [CAShapeLayer layer];
        _pulseLayer.fillColor = NSColor.clearColor.CGColor;
        _pulseLayer.strokeColor = [RLTheme mintAccent].CGColor;
        _pulseLayer.lineWidth = 1.2;
        _pulseLayer.opacity = 0.0f;
        _pulseLayer.hidden = YES;
        [self.layer addSublayer:_pulseLayer];
    }
    return self;
}

- (BOOL)isFlipped {
    return YES;
}

- (BOOL)acceptsFirstResponder {
    return YES;
}

- (NSUInteger)animationStartCount {
    return _animationStartCount;
}

- (void)resetAnimationStartCount {
    _animationStartCount = 0;
}

- (void)updateWithSnapshot:(const relay::core::SessionSnapshot &)snapshot {
    _snapshot = snapshot;
    [self recomputeLayout];
    [self rebuildAccessibilityElements];
    [self setNeedsDisplay:YES];
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    [self recomputeLayout];
    [self rebuildAccessibilityElements];
}

- (void)recomputeLayout {
    _renderedNodes.clear();
    const CGFloat w = NSWidth(self.bounds);
    const CGFloat h = NSHeight(self.bounds);
    if (w <= 1.0 || h <= 1.0 || _snapshot.actors.empty()) {
        return;
    }

    const CGFloat markSize = self.expandedMode ? 36.0 : 27.0;
    const CGFloat coordY = self.expandedMode ? (h * 0.22) : (h * 0.15);
    const CGFloat workerY = self.expandedMode ? (h * 0.67) : (h * 0.72);

    // Separate coordinator (first actor or role == Coordinator) and workers
    std::vector<relay::core::ActorState> coords;
    std::vector<relay::core::ActorState> activeWorkers;
    std::vector<relay::core::ActorState> finishedWorkers;

    for (const auto &actor : _snapshot.actors) {
        if (actor.role == "Coordinator" && coords.empty()) {
            coords.push_back(actor);
        } else {
            bool finished = (actor.status == relay::core::ActorStatus::Completed);
            if (finished) {
                finishedWorkers.push_back(actor);
            } else {
                activeWorkers.push_back(actor);
            }
        }
    }

    if (!coords.empty()) {
        RenderedNode node;
        node.actor = coords.front();
        node.center = NSMakePoint(w * 0.5, coordY);
        node.hitRect = NSMakeRect(node.center.x - 48.0, node.center.y - markSize * 0.5 - 6.0, 96.0, markSize + 40.0);
        _renderedNodes.push_back(node);
    }

    // Group finished workers when total workers > 3 while keeping active/waiting workers visible
    const size_t totalWorkers = activeWorkers.size() + finishedWorkers.size();
    std::vector<RenderedNode> workerNodes;

    if (totalWorkers > 3 && !finishedWorkers.empty()) {
        for (const auto &wActor : activeWorkers) {
            RenderedNode n;
            n.actor = wActor;
            workerNodes.push_back(n);
        }
        RenderedNode grouped;
        grouped.actor = finishedWorkers.back();
        grouped.actor.actor_id = std::to_string(finishedWorkers.size()) + " finished";
        grouped.actor.status_label = "Completed";
        grouped.isGroupedFinished = YES;
        grouped.groupedCount = static_cast<int>(finishedWorkers.size());
        workerNodes.push_back(grouped);
    } else {
        for (const auto &actor : _snapshot.actors) {
            if (!coords.empty() && actor.actor_id == coords.front().actor_id) {
                continue;
            }
            RenderedNode n;
            n.actor = actor;
            workerNodes.push_back(n);
        }
    }

    const size_t count = workerNodes.size();
    for (size_t i = 0; i < count; ++i) {
        CGFloat xFrac = 0.5;
        if (count == 2) {
            xFrac = (i == 0) ? 0.24 : 0.76;
        } else if (count > 2) {
            xFrac = 0.16 + (0.68 * static_cast<CGFloat>(i) / static_cast<CGFloat>(count - 1));
        }
        workerNodes[i].center = NSMakePoint(w * xFrac, workerY);
        workerNodes[i].hitRect = NSMakeRect(workerNodes[i].center.x - 46.0,
                                            workerNodes[i].center.y - markSize * 0.5 - 6.0,
                                            92.0,
                                            markSize + 40.0);
        _renderedNodes.push_back(workerNodes[i]);
    }
}

- (BOOL)canAnimateNow {
    if (self.motionSuppressed) return NO;
    if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) return NO;
    if (NSProcessInfo.processInfo.isLowPowerModeEnabled) return NO;
    NSWindow *win = self.window;
    if (!win || !win.isVisible) return NO;
    if ((win.occlusionState & NSWindowOcclusionStateVisible) == 0) return NO;
    return YES;
}

- (void)triggerHandoffPulseForActor:(const std::string &)actorId {
    if (![self canAnimateNow]) {
        return;
    }

    NSPoint targetCenter = NSZeroPoint;
    BOOL found = NO;
    for (const auto &node : _renderedNodes) {
        if (!node.isGroupedFinished && node.actor.actor_id == actorId) {
            targetCenter = node.center;
            found = YES;
            break;
        }
    }
    if (!found) {
        return;
    }

    const CGFloat markSize = self.expandedMode ? 36.0 : 27.0;
    [_pulseLayer removeAllAnimations];
    _pulseLayer.bounds = CGRectMake(0, 0, markSize, markSize);
    _pulseLayer.position = CGPointMake(targetCenter.x, targetCenter.y);
    CGPathRef pulsePath = CGPathCreateWithEllipseInRect(CGRectMake(0, 0, markSize, markSize), nullptr);
    _pulseLayer.path = pulsePath;
    CGPathRelease(pulsePath);
    _pulseLayer.hidden = NO;

    CABasicAnimation *scale = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    scale.fromValue = @(0.8);
    scale.toValue = @(1.8);

    CABasicAnimation *opacity = [CABasicAnimation animationWithKeyPath:@"opacity"];
    opacity.fromValue = @(0.8);
    opacity.toValue = @(0.0);

    CAAnimationGroup *group = [CAAnimationGroup animation];
    group.animations = @[scale, opacity];
    group.duration = 0.38;
    group.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    group.fillMode = kCAFillModeForwards;
    group.removedOnCompletion = YES;

    [_pulseLayer addAnimation:group forKey:@"relay-arrived"];
    _animationStartCount += 1;
}

- (void)cancelActiveAnimations {
    [_pulseLayer removeAllAnimations];
    _pulseLayer.hidden = YES;
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];

    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    const CGFloat w = NSWidth(self.bounds);
    const CGFloat h = NSHeight(self.bounds);

    // Background
    [[RLTheme mapBackground] setFill];
    NSRectFill(self.bounds);

    // Subtle 13px dot grid (#658d841c)
    CGContextSaveGState(ctx);
    CGContextSetRGBFillColor(ctx, 0x65 / 255.0, 0x8d / 255.0, 0x84 / 255.0, 0x1c / 255.0);
    for (CGFloat gx = 6.5; gx < w; gx += 13.0) {
        for (CGFloat gy = 6.5; gy < h; gy += 13.0) {
            CGContextFillEllipseInRect(ctx, CGRectMake(gx - 0.6, gy - 0.6, 1.2, 1.2));
        }
    }
    CGContextRestoreGState(ctx);

    // 3 static range ellipses (#6d928520)
    CGContextSaveGState(ctx);
    CGContextSetRGBStrokeColor(ctx, 0x6d / 255.0, 0x92 / 255.0, 0x85 / 255.0, 0x20 / 255.0);
    CGContextSetLineWidth(ctx, 1.0);
    const CGFloat cx = w * 0.5;
    const CGFloat cy = h * 0.25;
    const CGFloat radii[3][2] = {
        {w * 0.17, h * 0.21},
        {w * 0.31, h * 0.36},
        {w * 0.47, h * 0.53}
    };
    for (int i = 0; i < 3; ++i) {
        CGRect r = CGRectMake(cx - radii[i][0], cy - radii[i][1], radii[i][0] * 2.0, radii[i][1] * 2.0);
        CGContextStrokeEllipseInRect(ctx, r);
    }
    CGContextRestoreGState(ctx);

    if (_renderedNodes.empty()) {
        return;
    }

    const CGFloat markSize = self.expandedMode ? 36.0 : 27.0;
    const NSPoint coordCenter = _renderedNodes.front().center;

    // Draw smooth routed orthogonal-corner connectors (#6f9b91)
    CGContextSaveGState(ctx);
    CGContextSetRGBStrokeColor(ctx, 0x6f / 255.0, 0x9b / 255.0, 0x91 / 255.0, 1.0);
    CGContextSetLineWidth(ctx, 1.0);
    for (size_t i = 1; i < _renderedNodes.size(); ++i) {
        const NSPoint wc = _renderedNodes[i].center;
        const CGFloat startY = coordCenter.y + markSize * 0.5 + (self.expandedMode ? 40.0 : 35.0);
        const CGFloat endY = wc.y - markSize * 0.5 - 2.0;
        const CGFloat midY = std::round((startY + endY) * 0.5);
        const CGFloat dx = wc.x - coordCenter.x;
        const CGFloat r = std::min<CGFloat>(4.0, std::abs(dx) * 0.5);

        CGMutablePathRef path = CGPathCreateMutable();
        CGPathMoveToPoint(path, nullptr, coordCenter.x, startY);
        if (std::abs(dx) < 1.0) {
            CGPathAddLineToPoint(path, nullptr, wc.x, endY);
        } else {
            const CGFloat dir = (dx > 0) ? 1.0 : -1.0;
            CGPathAddLineToPoint(path, nullptr, coordCenter.x, midY - r);
            CGPathAddQuadCurveToPoint(path, nullptr, coordCenter.x, midY, coordCenter.x + dir * r, midY);
            CGPathAddLineToPoint(path, nullptr, wc.x - dir * r, midY);
            CGPathAddQuadCurveToPoint(path, nullptr, wc.x, midY, wc.x, midY + r);
            CGPathAddLineToPoint(path, nullptr, wc.x, endY);
        }
        CGContextAddPath(ctx, path);
        CGContextStrokePath(ctx);
        CGPathRelease(path);
    }
    CGContextRestoreGState(ctx);

    // Draw nodes
    for (size_t i = 0; i < _renderedNodes.size(); ++i) {
        const auto &node = _renderedNodes[i];
        const bool isCoord = (i == 0 && node.actor.role == "Coordinator");
        const bool isSelected = (!node.isGroupedFinished &&
                                 node.actor.actor_id == _snapshot.selected_actor_id);

        NSColor *ringColor = [NSColor colorWithSRGBRed:0x77/255.0 green:0x90/255.0 blue:0x87/255.0 alpha:1.0];
        NSColor *glyphColor = [NSColor colorWithSRGBRed:0x9c/255.0 green:0xb6/255.0 blue:0xad/255.0 alpha:1.0];
        if (node.actor.status == relay::core::ActorStatus::Failed) {
            ringColor = [RLTheme errorColor];
            glyphColor = [RLTheme errorColor];
        } else if (node.actor.status == relay::core::ActorStatus::Waiting ||
                   node.actor.status == relay::core::ActorStatus::Disconnected ||
                   node.actor.status == relay::core::ActorStatus::Unknown) {
            ringColor = [RLTheme warningColor];
            glyphColor = [RLTheme warningColor];
        }
        if (isSelected) {
            ringColor = [RLTheme mintAccent];
            glyphColor = [RLTheme mintAccent];
        }

        const CGRect circleRect = CGRectMake(node.center.x - markSize * 0.5,
                                             node.center.y - markSize * 0.5,
                                             markSize,
                                             markSize);

        // Selection halo (#8cdbc619)
        if (isSelected) {
            CGContextSaveGState(ctx);
            CGContextSetRGBStrokeColor(ctx, 0x8c/255.0, 0xdb/255.0, 0xc6/255.0, 0x28/255.0);
            CGContextSetLineWidth(ctx, 6.0);
            CGContextStrokeEllipseInRect(ctx, CGRectInset(circleRect, -2.0, -2.0));
            CGContextRestoreGState(ctx);
        }

        // Circle fill (#1c2a2d) & stroke
        CGContextSaveGState(ctx);
        CGContextSetRGBFillColor(ctx, 0x1c/255.0, 0x2a/255.0, 0x2d/255.0, 1.0);
        CGContextFillEllipseInRect(ctx, circleRect);
        CGContextSetStrokeColorWithColor(ctx, ringColor.CGColor);
        CGContextSetLineWidth(ctx, 1.2);
        if (node.actor.is_requested_only) {
            CGFloat dash[2] = {3.0, 2.0};
            CGContextSetLineDash(ctx, 0, dash, 2);
        }
        CGContextStrokeEllipseInRect(ctx, circleRect);
        CGContextRestoreGState(ctx);

        // Inner distinct shape
        CGContextSaveGState(ctx);
        CGContextSetFillColorWithColor(ctx, glyphColor.CGColor);
        CGContextSetStrokeColorWithColor(ctx, glyphColor.CGColor);
        if (isCoord) {
            // Rotated diamond
            CGContextTranslateCTM(ctx, node.center.x, node.center.y);
            CGContextRotateCTM(ctx, M_PI_4);
            CGContextFillRect(ctx, CGRectMake(-3.5, -3.5, 7.0, 7.0));
        } else if (node.actor.status == relay::core::ActorStatus::Failed) {
            // Warning triangle
            CGMutablePathRef tri = CGPathCreateMutable();
            CGPathMoveToPoint(tri, nullptr, node.center.x, node.center.y - 4.5);
            CGPathAddLineToPoint(tri, nullptr, node.center.x + 4.5, node.center.y + 3.5);
            CGPathAddLineToPoint(tri, nullptr, node.center.x - 4.5, node.center.y + 3.5);
            CGPathCloseSubpath(tri);
            CGContextAddPath(ctx, tri);
            CGContextFillPath(ctx);
            CGPathRelease(tri);
        } else if (node.actor.actor_id == "Verifier" ||
                   node.actor.status == relay::core::ActorStatus::Queued ||
                   node.actor.status == relay::core::ActorStatus::Completed) {
            // Hollow circle
            CGContextSetLineWidth(ctx, 1.8);
            CGContextStrokeEllipseInRect(ctx, CGRectMake(node.center.x - 3.5, node.center.y - 3.5, 7.0, 7.0));
        } else {
            // Solid square
            CGContextFillRect(ctx, CGRectMake(node.center.x - 3.5, node.center.y - 3.5, 7.0, 7.0));
        }
        CGContextRestoreGState(ctx);

        // Labels (name + status)
        NSString *nameStr = [NSString stringWithUTF8String:node.actor.actor_id.c_str()] ?: @"Actor";
        NSString *subStr = [NSString stringWithUTF8String:node.actor.status_label.c_str()] ?: @"";
        if (isCoord && subStr.length == 0) {
            subStr = @"Coordinator";
        }

        NSDictionary *nameAttrs = @{
            NSFontAttributeName: [RLTheme uiFontOfSize:(self.expandedMode ? 14.0 : 12.0) weight:NSFontWeightSemibold],
            NSForegroundColorAttributeName: isSelected ? [RLTheme mintAccent] : [RLTheme primaryText]
        };
        NSDictionary *subAttrs = @{
            NSFontAttributeName: [RLTheme monoFontOfSize:(self.expandedMode ? 11.5 : 10.0) weight:NSFontWeightRegular],
            NSForegroundColorAttributeName: [RLTheme mutedText]
        };

        NSSize nameSize = [nameStr sizeWithAttributes:nameAttrs];
        CGFloat labelTop = node.center.y + markSize * 0.5 + 6.0;
        NSRect nameRect = NSMakeRect(std::round(node.center.x - nameSize.width * 0.5) - 3.0,
                                     labelTop,
                                     nameSize.width + 6.0,
                                     nameSize.height);
        [[RLTheme mapBackground] setFill];
        NSRectFill(nameRect);
        [nameStr drawAtPoint:NSMakePoint(nameRect.origin.x + 3.0, labelTop) withAttributes:nameAttrs];

        if (subStr.length > 0) {
            NSSize subSize = [subStr sizeWithAttributes:subAttrs];
            CGFloat subTop = labelTop + nameSize.height + 1.0;
            NSRect subRect = NSMakeRect(std::round(node.center.x - subSize.width * 0.5) - 2.0,
                                        subTop,
                                        subSize.width + 4.0,
                                        subSize.height);
            [[RLTheme mapBackground] setFill];
            NSRectFill(subRect);
            [subStr drawAtPoint:NSMakePoint(subRect.origin.x + 2.0, subTop) withAttributes:subAttrs];
        }
    }
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    for (const auto &node : _renderedNodes) {
        if (!node.isGroupedFinished && NSPointInRect(pt, node.hitRect)) {
            [self.window makeFirstResponder:self];
            if (self.onSelectActor) {
                self.onSelectActor(node.actor.actor_id);
            }
            return;
        }
    }
    [super mouseDown:event];
}

- (void)keyDown:(NSEvent *)event {
    if (_renderedNodes.empty()) {
        [super keyDown:event];
        return;
    }

    int dir = 0;
    if (event.keyCode == 123 || event.keyCode == 126) dir = -1; // Left / Up
    else if (event.keyCode == 124 || event.keyCode == 125) dir = 1; // Right / Down

    if (dir != 0) {
        std::vector<std::string> selectable;
        for (const auto &n : _renderedNodes) {
            if (!n.isGroupedFinished) selectable.push_back(n.actor.actor_id);
        }
        if (selectable.empty()) return;

        int currentIdx = 0;
        for (size_t i = 0; i < selectable.size(); ++i) {
            if (selectable[i] == _snapshot.selected_actor_id) {
                currentIdx = static_cast<int>(i);
                break;
            }
        }
        int nextIdx = (currentIdx + dir + static_cast<int>(selectable.size())) % static_cast<int>(selectable.size());
        if (self.onSelectActor) {
            self.onSelectActor(selectable[nextIdx]);
        }
        return;
    }

    [super keyDown:event];
}

#pragma mark - VoiceOver Accessibility

- (void)rebuildAccessibilityElements {
    [_axElements removeAllObjects];
    for (const auto &node : _renderedNodes) {
        NSAccessibilityElement *el = [NSAccessibilityElement accessibilityElementWithRole:NSAccessibilityButtonRole
                                                                                  frame:NSAccessibilityFrameInView(self, node.hitRect)
                                                                                  label:[NSString stringWithFormat:@"%s, %s",
                                                                                         node.actor.actor_id.c_str(),
                                                                                         node.actor.status_label.c_str()]
                                                                                 parent:self];
        el.accessibilitySelected = (!node.isGroupedFinished && node.actor.actor_id == _snapshot.selected_actor_id);
        [_axElements addObject:el];
    }
}

- (BOOL)isAccessibilityElement {
    return NO;
}

- (NSArray *)accessibilityChildren {
    return _axElements;
}

@end
