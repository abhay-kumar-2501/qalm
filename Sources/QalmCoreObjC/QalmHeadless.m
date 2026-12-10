#import "QalmCoreObjC.h"
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <crt_externs.h>
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>

// Headless mode: tests run on the user's own Mac (local runs and the self-hosted CI runner), so no
// test may ever draw a window on the real screen or bring an app to the front. When the process is
// a test runner, NSWindow keeps its full AppKit state (ordered in, isVisible, key, frame, the alpha
// and ignoresMouseEvents the code asked for) but the window server always gets alpha 0 and
// ignoresMouseEvents YES, and the app never activates. In the app nothing here is installed, so
// production behavior is unchanged.

static BOOL QalmHeadlessActive = NO;
static char QalmRequestedAlphaKey;
static char QalmRequestedIgnoresKey;

static BOOL QalmEnvironmentSays(const char *name) {
    const char *value = getenv(name);
    return value != NULL && value[0] != '\0' && strcmp(value, "0") != 0;
}

static BOOL QalmIsRunner(const char *path) {
    if (path == NULL) { return NO; }
    const char *slash = strrchr(path, '/');
    const char *name = slash ? slash + 1 : path;
    if (strcmp(name, "xctest") == 0 || strcmp(name, "swiftpm-testing-helper") == 0) { return YES; }
    size_t length = strlen(name);
    return length > 7 && strcmp(name + length - 7, ".xctest") == 0;
}

/// The same signals as `RealDirectoryTrap.looksLikeTestProcess`, readable before any Swift runs:
/// `QALM_HEADLESS` (scripts/test.sh sets it), the test runners' own variables, the runner
/// executable, or a `.xctest` bundle among the arguments.
static BOOL QalmLooksLikeTestProcess(void) {
    if (QalmEnvironmentSays("QALM_HEADLESS") || getenv("XCTestConfigurationFilePath") != NULL
        || getenv("SWIFT_TESTING") != NULL) {
        return YES;
    }
    if (QalmIsRunner(getprogname())) { return YES; }
    int argc = *_NSGetArgc();
    char **argv = *_NSGetArgv();
    for (int i = 1; i < argc; i++) {
        if (QalmIsRunner(argv[i])) { return YES; }
    }
    return NO;
}

/// Replaces `selector` on `cls` (the class's own method, so subclasses calling super reach it) and
/// returns the original implementation.
static IMP QalmReplace(Class cls, SEL selector, id block) {
    Method method = class_getInstanceMethod(cls, selector);
    if (method == NULL) { return NULL; }
    return method_setImplementation(method, imp_implementationWithBlock(block));
}

typedef void (*QalmSetAlphaIMP)(id, SEL, CGFloat);
typedef CGFloat (*QalmAlphaIMP)(id, SEL);
typedef void (*QalmSetBoolIMP)(id, SEL, BOOL);
typedef BOOL (*QalmBoolIMP)(id, SEL);
typedef void (*QalmSenderIMP)(id, SEL, id);
typedef void (*QalmVoidIMP)(id, SEL);
typedef void (*QalmOrderIMP)(id, SEL, NSWindowOrderingMode, NSInteger);

static QalmSetAlphaIMP originalSetAlpha;
static QalmAlphaIMP originalAlpha;
static QalmSetBoolIMP originalSetIgnores;
static QalmBoolIMP originalIgnores;

/// Before a window is ordered in: remember what the code asked for, then hide it from the screen.
static void QalmHide(NSWindow *window) {
    if (objc_getAssociatedObject(window, &QalmRequestedAlphaKey) == nil) {
        CGFloat alpha = originalAlpha(window, @selector(alphaValue));
        objc_setAssociatedObject(window, &QalmRequestedAlphaKey, @(alpha), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (objc_getAssociatedObject(window, &QalmRequestedIgnoresKey) == nil) {
        BOOL ignores = originalIgnores(window, @selector(ignoresMouseEvents));
        objc_setAssociatedObject(window, &QalmRequestedIgnoresKey, @(ignores), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    originalSetAlpha(window, @selector(setAlphaValue:), 0);
    originalSetIgnores(window, @selector(setIgnoresMouseEvents:), YES);
}

/// True when the method was called from macOS itself (AppKit and the other system libraries)
/// rather than from qalm or a test. AppKit reads `alphaValue` and `ignoresMouseEvents` to tell the
/// window server what to draw, so it must get the real values (0 and YES); qalm's code and the
/// tests get the values they set. `caller` is the return address: the block trampoline and
/// objc_msgSend both jump without a new frame, so it is the instruction after the message send.
static BOOL QalmCallerIsSystem(const void *caller) {
    Dl_info info;
    if (dladdr(caller, &info) == 0 || info.dli_fname == NULL) { return NO; }
    return strncmp(info.dli_fname, "/System/", 8) == 0 || strncmp(info.dli_fname, "/usr/lib/", 9) == 0;
}

static void QalmInstallHeadless(void) {
    Class window = [NSWindow class];

    // Alpha and mouse events: the code sees what it set; the window server always gets 0 / YES.
    originalSetAlpha = (QalmSetAlphaIMP)QalmReplace(window, @selector(setAlphaValue:), ^(NSWindow *self, CGFloat alpha) {
        objc_setAssociatedObject(self, &QalmRequestedAlphaKey, @(alpha), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        originalSetAlpha(self, @selector(setAlphaValue:), 0);
    });
    originalAlpha = (QalmAlphaIMP)QalmReplace(window, @selector(alphaValue), ^CGFloat(NSWindow *self) {
        NSNumber *requested = objc_getAssociatedObject(self, &QalmRequestedAlphaKey);
        if (requested == nil || QalmCallerIsSystem(__builtin_return_address(0))) {
            return originalAlpha(self, @selector(alphaValue));
        }
        return requested.doubleValue;
    });
    originalSetIgnores = (QalmSetBoolIMP)QalmReplace(window, @selector(setIgnoresMouseEvents:), ^(NSWindow *self, BOOL ignores) {
        objc_setAssociatedObject(self, &QalmRequestedIgnoresKey, @(ignores), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        originalSetIgnores(self, @selector(setIgnoresMouseEvents:), YES);
    });
    originalIgnores = (QalmBoolIMP)QalmReplace(window, @selector(ignoresMouseEvents), ^BOOL(NSWindow *self) {
        NSNumber *requested = objc_getAssociatedObject(self, &QalmRequestedIgnoresKey);
        if (requested == nil || QalmCallerIsSystem(__builtin_return_address(0))) {
            return originalIgnores(self, @selector(ignoresMouseEvents));
        }
        return requested.boolValue;
    });

    // Every way of ordering a window in hides it first.
    static QalmOrderIMP originalOrder;
    originalOrder = (QalmOrderIMP)QalmReplace(window, @selector(orderWindow:relativeTo:),
                                              ^(NSWindow *self, NSWindowOrderingMode place, NSInteger other) {
        if (place != NSWindowOut) { QalmHide(self); }
        originalOrder(self, @selector(orderWindow:relativeTo:), place, other);
    });
    static QalmSenderIMP originalOrderFront, originalMakeKeyAndOrderFront, originalOrderBack;
    originalOrderFront = (QalmSenderIMP)QalmReplace(window, @selector(orderFront:), ^(NSWindow *self, id sender) {
        QalmHide(self);
        originalOrderFront(self, @selector(orderFront:), sender);
    });
    originalOrderBack = (QalmSenderIMP)QalmReplace(window, @selector(orderBack:), ^(NSWindow *self, id sender) {
        QalmHide(self);
        originalOrderBack(self, @selector(orderBack:), sender);
    });
    originalMakeKeyAndOrderFront = (QalmSenderIMP)QalmReplace(window, @selector(makeKeyAndOrderFront:), ^(NSWindow *self, id sender) {
        QalmHide(self);
        originalMakeKeyAndOrderFront(self, @selector(makeKeyAndOrderFront:), sender);
    });
    static QalmVoidIMP originalOrderFrontRegardless;
    originalOrderFrontRegardless = (QalmVoidIMP)QalmReplace(window, @selector(orderFrontRegardless), ^(NSWindow *self) {
        QalmHide(self);
        originalOrderFrontRegardless(self, @selector(orderFrontRegardless));
    });
    static QalmSetBoolIMP originalSetIsVisible;
    originalSetIsVisible = (QalmSetBoolIMP)QalmReplace(window, @selector(setIsVisible:), ^(NSWindow *self, BOOL visible) {
        if (visible) { QalmHide(self); }
        originalSetIsVisible(self, @selector(setIsVisible:), visible);
    });

    // A test never brings itself (or another app) to the front.
    QalmReplace([NSApplication class], @selector(activate), ^(NSApplication *self) {});
    QalmReplace([NSApplication class], @selector(activateIgnoringOtherApps:), ^(NSApplication *self, BOOL flag) {});
    QalmReplace([NSRunningApplication class], @selector(activateWithOptions:),
                ^BOOL(NSRunningApplication *self, NSApplicationActivationOptions options) { return NO; });
}

__attribute__((constructor)) static void QalmHeadlessLoad(void) {
    if (!QalmLooksLikeTestProcess()) { return; }
    QalmHeadlessActive = YES;
    QalmInstallHeadless();
}

BOOL QalmHeadlessIsActive(void) {
    return QalmHeadlessActive;
}
