// JiboAppStoreTabFix — companion fix for 季伯液态 v2.4 in App Store only.
// roothide5: the companion dylib never loaded at all in roothide2-4.
// It was arm64-only; App Store is an Apple arm64e process on A12+ and
// dyld/ElleKit will not inject a plain arm64 slice into it (the stock
// liquidass dylib is fat arm64+arm64e, ours was not). "Tap fixes it"
// was liquidass's own relayout, not this fix. roothide5 must be built
// fat arm64+arm64e with Xcode's linker (GitHub Actions macOS), signed
// with ldid. Local ld64.lld cannot emit arm64e (silently emits arm64).
// Extra hardening vs roothide4, in case hierarchy/remap also bites:
//   - buttons found recursively (not only direct subviews), frames
//     converted into bar coordinates before judging/writing;
//   - no badness threshold: correct slot frames are written on every
//     pass (idempotent), so a remap squeeze-back is undone <=0.5s;
//   - os_log marker on load + first correction to prove injection.
//
// Root cause found in roothide3: it installed hooks with
// method_setImplementation on methods obtained via
// class_getInstanceMethod(UITabBar/UITabBarButton, ...). For selectors
// the subclass does not override itself (notably didMoveToWindow, and
// possibly setFrame:/layoutSubviews depending on iOS version),
// class_getInstanceMethod returns the *UIView* method, so
// method_setImplementation replaced it on UIView itself. The hook then
// ran for every view in the app, and HookedDidMoveToWindow assigned
// knownBar = self for arbitrary views. After that, FindTabBar() kept
// returning that non-tab-bar view (it has a window), StockButtons()
// found no buttons in it, and every proactive path — the timer, the
// coalesced async fix, the follow-up passes — silently did nothing.
// The only path that still worked was the synchronous FixTabBar(self)
// inside the tab bar's own layoutSubviews, which a tap triggers.
// Hence: garbled until tapped, exactly as reported on device.
//
// roothide4 fixes the trigger, geometry unchanged from roothide2/3
// (proven correct on device once it runs):
//   1. Safe swizzle: if the subclass does not directly implement the
//      selector, class_addMethod adds the hook on the subclass only;
//      UIView's method is never touched. If liquidass already hooked
//      the selector on the subclass, we chain its IMP as orig.
//   2. Every hook re-checks the receiver's class before touching
//      knownBar, and FindTabBar validates knownBar (class + window +
//      at least 2 stock buttons) before trusting the cache, else it
//      searches the scene windows for the real tab bar.
//   3. Timer runs in NSRunLoopCommonModes (roothide3's default-mode
//      timer also stalls during scroll tracking), 0.1s burst for 15s
//      after install / becoming active, then 0.5s steady. Ticks only
//      read frames and write when squeezed/off-slot.
//   4. Detection also compares each button's center/width against its
//      expected slot, not just overall span, so a shifted-but-spanning
//      bar is corrected too.
//   5. Hooks install synchronously in the constructor (classes are
//      already loaded with UIKit), with async retries as fallback.
// Frames are still written via CALayer position/bounds to bypass
// liquidass's UITabBarButton setFrame: remap. Liquid glass pill/lens
// stay enabled; no exclusion list involved.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <stdlib.h>
#include <os/log.h>

static IMP origLayoutSubviews = NULL;
static IMP origDidMoveToWindow = NULL;
static IMP origButtonSetFrame = NULL;
static __weak UITabBar *knownBar = nil;
static BOOL fixScheduled = NO;
static NSTimer *fixTimer = nil;
static NSInteger burstTicksLeft = 0;

static NSArray<UIView *> *StockButtons(UITabBar *bar) {
    Class cls = objc_getClass("UITabBarButton");
    if (!cls) return @[];
    NSMutableArray *out = [NSMutableArray array];
    NSMutableArray *stack = [bar.subviews mutableCopy];
    while (stack.count) {
        UIView *v = stack.lastObject; [stack removeLastObject];
        if ([v isKindOfClass:cls]) [out addObject:v];
        else [stack addObjectsFromArray:v.subviews];
    }
    [out sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        CGFloat ax = CGRectGetMidX([a.superview convertRect:a.frame toView:bar]);
        CGFloat bx = CGRectGetMidX([b.superview convertRect:b.frame toView:bar]);
        return [@(ax) compare:@(bx)];
    }];
    return out;
}

static BOOL IsTabBar(id obj) {
    Class cls = objc_getClass("UITabBar");
    return cls && [obj isKindOfClass:cls];
}

static void FixTabBar(UITabBar *bar) {
    if (!IsTabBar(bar) || !bar.window) return;
    NSArray<UIView *> *buttons = StockButtons(bar);
    NSUInteger count = buttons.count;
    if (count < 2) return;
    knownBar = bar;
    CGFloat barW = CGRectGetWidth(bar.bounds);
    CGFloat barH = CGRectGetHeight(bar.bounds);
    if (barW < 100 || barH < 40) return;

    BOOL landscape = bar.window.bounds.size.width > bar.window.bounds.size.height;
    CGFloat pillH = landscape ? 52.0 : 62.0;
    CGFloat minInset = landscape ? 24.0 : 21.0;
    CGFloat slotW = landscape ? 110.0 : 88.6666666667;
    CGFloat edgePad = landscape ? 12.0 : 8.0;
    CGFloat avail = MAX(0.0, barW - minInset * 2.0);
    CGFloat pillW = MIN(avail, slotW * (CGFloat)count + edgePad * 2.0);
    if (pillW < 80) return;
    CGFloat pillX = (barW - pillW) * 0.5;
    CGFloat gap = (bar.safeAreaInsets.bottom > 0)
        ? (landscape ? 17.0 : 21.0)
        : (landscape ? 8.0 : 10.0);
    CGFloat pillY = barH - gap - pillH;
    CGFloat innerX = pillX + 4.0;
    CGFloat innerW = pillW - 8.0;
    CGFloat w = innerW / (CGFloat)count;

    // No threshold (roothide5): always write the correct slots.
    // Idempotent; undoes any liquidass remap squeeze-back each pass.
    static BOOL logged = NO;
    if (!logged) {
        logged = YES;
        os_log(OS_LOG_DEFAULT, "[JiboTabFix] correcting %lu buttons barW=%.1f",
               (unsigned long)count, barW);
    }
    for (NSUInteger i = 0; i < count; i++) {
        UIView *b = buttons[i];
        CGRect fBar = CGRectMake(innerX + w * (CGFloat)i, pillY, w, pillH);
        CGRect f = b.superview ? [bar convertRect:fBar toView:b.superview] : fBar;
        // Bypass liquidass setFrame: remap by writing the layer directly.
        b.layer.bounds = CGRectMake(0, 0, f.size.width, f.size.height);
        b.layer.position = CGPointMake(CGRectGetMidX(f), CGRectGetMidY(f));
        // Recenter glyph + label horizontally inside the resized button.
        for (UIView *sub in b.subviews) {
            NSString *name = NSStringFromClass(sub.class);
            if ([name isEqualToString:@"UITabBarSwappableImageView"] ||
                [name isEqualToString:@"UITabBarButtonLabel"]) {
                CGPoint p = sub.layer.position;
                p.x = f.size.width * 0.5;
                sub.layer.position = p;
            }
        }
    }
}

static UITabBar *FindTabBar(void) {
    // Trust the cache only if it is really a tab bar with buttons.
    if (IsTabBar(knownBar) && knownBar.window &&
        StockButtons(knownBar).count >= 2) return knownBar;
    knownBar = nil;
    Class cls = objc_getClass("UITabBar");
    if (!cls) return nil;
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:objc_getClass("UIWindowScene")]) {
            [windows addObjectsFromArray:((UIWindowScene *)scene).windows];
        }
    }
    if (!windows.count) [windows addObjectsFromArray:UIApplication.sharedApplication.windows];
    for (UIWindow *win in windows) {
        NSMutableArray *stack = [NSMutableArray arrayWithObject:win];
        while (stack.count) {
            UIView *v = stack.lastObject; [stack removeLastObject];
            if ([v isKindOfClass:cls] && v.window &&
                StockButtons((UITabBar *)v).count >= 2) {
                knownBar = (UITabBar *)v;
                return knownBar;
            }
            [stack addObjectsFromArray:v.subviews];
        }
    }
    return nil;
}

static void ScheduleFix(void) {
    if (fixScheduled) return;
    fixScheduled = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        fixScheduled = NO;
        FixTabBar(FindTabBar());
    });
}

static void ScheduleFollowUps(void) {
    for (NSNumber *d in @[@0.05, @0.15, @0.35, @0.8, @1.5]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(d.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            FixTabBar(FindTabBar());
        });
    }
}

static void StartTimer(BOOL burst) {
    [fixTimer invalidate];
    burstTicksLeft = burst ? 150 : 0; // 150 x 0.1s = 15s burst
    fixTimer = [NSTimer timerWithTimeInterval:(burst ? 0.1 : 0.5)
                                      repeats:YES
                                        block:^(NSTimer *t) {
        FixTabBar(FindTabBar());
        if (burstTicksLeft > 0 && --burstTicksLeft == 0) StartTimer(NO);
    }];
    // Common modes: keep firing during scroll tracking / animations,
    // unlike a default-mode scheduledTimer.
    [[NSRunLoop mainRunLoop] addTimer:fixTimer forMode:NSRunLoopCommonModes];
}

static void HookedLayoutSubviews(UITabBar *self, SEL _cmd) {
    if (origLayoutSubviews) ((void (*)(id, SEL))origLayoutSubviews)(self, _cmd);
    if (!IsTabBar(self)) return;
    knownBar = self;
    FixTabBar(self);
    ScheduleFix();
}

static void HookedDidMoveToWindow(UITabBar *self, SEL _cmd) {
    if (origDidMoveToWindow) ((void (*)(id, SEL))origDidMoveToWindow)(self, _cmd);
    if (!IsTabBar(self)) return;
    if (self.window) {
        knownBar = self;
        ScheduleFix();
        ScheduleFollowUps();
    }
}

static void HookedButtonSetFrame(UIView *self, SEL _cmd, CGRect frame) {
    if (origButtonSetFrame) ((void (*)(id, SEL, CGRect))origButtonSetFrame)(self, _cmd, frame);
    UIView *parent = self.superview;
    if (IsTabBar(parent)) {
        knownBar = (UITabBar *)parent;
        ScheduleFix();
    }
}

// Hook cls's selector without ever mutating a superclass method:
// replace only when cls implements it directly (possibly via an
// earlier tweak hook, which we then chain), otherwise add the hook
// as a new method on cls and chain the inherited implementation.
static IMP SafeHook(Class cls, SEL sel, IMP hook) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NULL;
    IMP orig = method_getImplementation(m);
    unsigned int n = 0;
    Method *list = class_copyMethodList(cls, &n);
    BOOL direct = NO;
    for (unsigned int i = 0; i < n; i++) {
        if (method_getName(list[i]) == sel) { direct = YES; break; }
    }
    if (list) free(list);
    if (direct) {
        method_setImplementation(m, hook);
    } else if (!class_addMethod(cls, sel, hook, method_getTypeEncoding(m))) {
        return NULL;
    }
    return orig;
}

static void Install(void) {
    static BOOL installed = NO;
    if (installed) return;
    Class barCls = objc_getClass("UITabBar");
    Class btnCls = objc_getClass("UITabBarButton");
    if (!barCls || !btnCls) return; // retry on next scheduled attempt
    installed = YES;

    origLayoutSubviews = SafeHook(barCls, @selector(layoutSubviews),
                                  (IMP)HookedLayoutSubviews);
    origDidMoveToWindow = SafeHook(barCls, @selector(didMoveToWindow),
                                   (IMP)HookedDidMoveToWindow);
    origButtonSetFrame = SafeHook(btnCls, @selector(setFrame:),
                                  (IMP)HookedButtonSetFrame);

    dispatch_async(dispatch_get_main_queue(), ^{
        ScheduleFix();
        ScheduleFollowUps();
        StartTimer(YES);
        [[NSNotificationCenter defaultCenter]
            addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
                        ScheduleFix();
                        ScheduleFollowUps();
                        StartTimer(YES);
                    }];
    });
}

__attribute__((constructor)) static void Init(void) {
    NSString *bid = NSBundle.mainBundle.bundleIdentifier;
    if (![bid isEqualToString:@"com.apple.AppStore"]) return;
    os_log(OS_LOG_DEFAULT, "[JiboTabFix] loaded roothide5 in %{public}@", bid);
    Install(); // synchronously: UIKit classes are already loaded
    for (NSNumber *d in @[@0.3, @1.0, @2.0]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(d.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ Install(); });
    }
}
