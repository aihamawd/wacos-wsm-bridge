#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include <errno.h>
#include <math.h>
#include <string.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

static NSString *const kDirectory = @"Library/Caches/WSM/DockBridge";
static NSString *const kIdentifier = @"local.wsm.window-dock-bridge";

static id Attribute(AXUIElementRef element, CFStringRef key) {
    CFTypeRef value = NULL;
    if (!element || AXUIElementCopyAttributeValue(element, key, &value) != kAXErrorSuccess) return nil;
    return CFBridgingRelease(value);
}

static AXUIElementRef Element(id object) {
    if (!object) return NULL;
    CFTypeRef value = (__bridge CFTypeRef)object;
    return CFGetTypeID(value) == AXUIElementGetTypeID() ? (AXUIElementRef)value : NULL;
}

static NSArray *Children(AXUIElementRef element) {
    id children = Attribute(element, kAXChildrenAttribute);
    return [children isKindOfClass:NSArray.class] ? children : @[];
}

static NSString *String(id value) {
    return [value isKindOfClass:NSString.class] ? value : @"";
}

static NSString *Role(AXUIElementRef element) {
    return String(Attribute(element, kAXRoleAttribute));
}

static BOOL HasAction(AXUIElementRef element, CFStringRef action) {
    CFArrayRef actions = NULL;
    if (!element || AXUIElementCopyActionNames(element, &actions) != kAXErrorSuccess) return NO;
    return [CFBridgingRelease(actions) containsObject:(__bridge NSString *)action];
}

static NSString *Title(AXUIElementRef element) {
    NSString *title = String(Attribute(element, kAXTitleAttribute));
    if (!title.length) title = String(Attribute(element, kAXDescriptionAttribute));
    return [[title componentsSeparatedByCharactersInSet:NSCharacterSet.controlCharacterSet]
        componentsJoinedByString:@" "];
}

static NSURL *DockURL(AXUIElementRef element) {
    id value = Attribute(element, kAXURLAttribute);
    if ([value isKindOfClass:NSURL.class]) return value;
    NSString *url = String(value);
    if ([url hasPrefix:@"/"]) return [NSURL fileURLWithPath:url];
    return url.length ? [NSURL URLWithString:url] : nil;
}

static id FindDockItem(AXUIElementRef node, NSString *bundle, NSURL *appURL, NSUInteger depth) {
    if (!node || !depth) return nil;
    NSURL *url = DockURL(node);
    if (url.isFileURL) {
        NSURL *canonical = url.URLByResolvingSymlinksInPath;
        NSString *idAtURL = [NSBundle bundleWithURL:canonical].bundleIdentifier;
        if ((idAtURL.length && [idAtURL caseInsensitiveCompare:bundle] == NSOrderedSame) ||
            (appURL && [canonical.path isEqualToString:appURL.path])) return (__bridge id)node;
    }
    for (id child in Children(node)) {
        id match = FindDockItem(Element(child), bundle, appURL, depth - 1);
        if (match) return match;
    }
    return nil;
}

static id FindMenu(AXUIElementRef node, NSUInteger depth, NSUInteger *budget) {
    if (!node || !depth || !*budget) return nil;
    --*budget;
    id shown = Attribute(node, CFSTR("AXShownMenuUIElement"));
    if (Element(shown) && [Role(Element(shown)) isEqualToString:@"AXMenu"]) return shown;
    if ([Role(node) isEqualToString:@"AXMenu"] && Children(node).count) return (__bridge id)node;
    for (id child in Children(node)) {
        id found = FindMenu(Element(child), depth - 1, budget);
        if (found) return found;
    }
    return nil;
}

static BOOL BelongsToMenu(AXUIElementRef item, AXUIElementRef menu) {
    id current = (__bridge id)item;
    for (NSUInteger i = 0; current && i < 16; ++i) {
        AXUIElementRef element = Element(current);
        if (element && CFEqual(element, menu)) return YES;
        current = Attribute(element, kAXParentAttribute);
    }
    return NO;
}

static BOOL WindowGeometry(AXUIElementRef element, CGPoint *position, CGSize *size) {
    id p = Attribute(element, kAXPositionAttribute);
    id s = Attribute(element, kAXSizeAttribute);
    if (!p || !s || CFGetTypeID((__bridge CFTypeRef)p) != AXValueGetTypeID() ||
        CFGetTypeID((__bridge CFTypeRef)s) != AXValueGetTypeID()) return NO;
    return AXValueGetValue((__bridge AXValueRef)p, kAXValueCGPointType, position) &&
           AXValueGetValue((__bridge AXValueRef)s, kAXValueCGSizeType, size);
}

static BOOL NearGeometry(CGRect frame, CGPoint position, CGSize size) {
    return fabs(frame.origin.x - position.x) <= 2 && fabs(frame.origin.y - position.y) <= 2 &&
           fabs(frame.size.width - size.width) <= 2 && fabs(frame.size.height - size.height) <= 2;
}

static BOOL SetWindowGeometry(AXUIElementRef window, CFStringRef attribute, AXValueType type, const void *data) {
    AXValueRef value = AXValueCreate(type, data);
    if (!value) return NO;
    AXError error = AXUIElementSetAttributeValue(window, attribute, value);
    CFRelease(value);
    return error == kAXErrorSuccess;
}

static NSString *PlaceWindow(NSArray<NSString *> *parts) {
    long long values[6];
    for (NSUInteger i = 0; i < 6; ++i) {
        NSScanner *scanner = [NSScanner scannerWithString:parts[i + 1]];
        if (![scanner scanLongLong:&values[i]] || !scanner.isAtEnd || values[i] < INT32_MIN || values[i] > UINT32_MAX)
            return @"ERR\trequest\n";
    }
    if (values[0] < 1 || values[1] < 1 || values[1] > INT32_MAX) return @"ERR\trequest\n";
    const CGRect requested = CGRectMake(values[2], values[3], values[4], values[5]);
    const CGRect display = CGDisplayBounds(CGMainDisplayID());
    if (requested.size.width < 32 || requested.size.height < 32 ||
        requested.size.width > 2 * display.size.width || requested.size.height > 2 * display.size.height ||
        !CGRectIntersectsRect(requested, display)) return @"ERR\toffscreen\n";
    const CGWindowID windowID = (CGWindowID)values[0];
    const pid_t pid = (pid_t)values[1];
    NSArray *descriptions = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionIncludingWindow, windowID));
    NSDictionary *exact = descriptions.firstObject;
    if ([exact[(__bridge NSString *)kCGWindowNumber] unsignedIntValue] != windowID ||
        [exact[(__bridge NSString *)kCGWindowOwnerPID] intValue] != pid ||
        [exact[(__bridge NSString *)kCGWindowLayer] intValue] != 0) return @"ERR\tstale\n";
    CGRect current;
    id rawBounds = exact[(__bridge NSString *)kCGWindowBounds];
    if (![rawBounds isKindOfClass:NSDictionary.class] ||
        !CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)rawBounds, &current))
        return @"ERR\tstale\n";
    id application = CFBridgingRelease(AXUIElementCreateApplication(pid));
    AXUIElementSetMessagingTimeout(Element(application), 0.6);
    id raw = Attribute(Element(application), kAXWindowsAttribute);
    if (![raw isKindOfClass:NSArray.class]) return @"ERR\tno-windows\n";
    id found = nil;
    for (id candidate in raw) {
        CGPoint position; CGSize size;
        if (!WindowGeometry(Element(candidate), &position, &size) || !NearGeometry(current, position, size)) continue;
        if (found) return @"ERR\tambiguous\n";
        found = candidate;
    }
    AXUIElementRef window = Element(found);
    if (!window) return @"ERR\tunmatched\n";
    Boolean movable = false, resizable = false;
    AXUIElementIsAttributeSettable(window, kAXPositionAttribute, &movable);
    AXUIElementIsAttributeSettable(window, kAXSizeAttribute, &resizable);
    if (!movable || !resizable) return @"ERR\tfixed-window\n";

    if (!NearGeometry(requested, current.origin, current.size)) {
        // Moving first provides room for the app to grow. Reapply the final
        // origin after AppKit has constrained the size to its own limits.
        BOOL moved = SetWindowGeometry(window, kAXPositionAttribute, kAXValueCGPointType, &requested.origin);
        BOOL resized = SetWindowGeometry(window, kAXSizeAttribute, kAXValueCGSizeType, &requested.size);
        BOOL aligned = SetWindowGeometry(window, kAXPositionAttribute, kAXValueCGPointType, &requested.origin);
        if (!moved && !resized && !aligned) return @"ERR\tplacement\n";
    }
    CGPoint finalPosition; CGSize finalSize;
    if (!WindowGeometry(window, &finalPosition, &finalSize)) return @"OK\trefresh\n";
    return [NSString stringWithFormat:@"OK\tframe\t%.0f\t%.0f\t%.0f\t%.0f\n",
        finalPosition.x, finalPosition.y, finalSize.width, finalSize.height];
}

@interface DockBridge : NSObject
@property(nonatomic, strong) id menu;
@property(nonatomic, copy) NSString *token;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, id> *actions;
@property(nonatomic) NSUInteger nextRow;
@property(nonatomic) NSTimeInterval expires;
- (NSString *)handle:(NSString *)request;
- (void)expire;
@end

@implementation DockBridge

- (void)finish:(BOOL)dismiss {
    AXUIElementRef menu = Element(self.menu);
    if (dismiss && menu && [Role(menu) isEqualToString:@"AXMenu"] && Children(menu).count) {
        if (HasAction(menu, kAXCancelAction)) {
            AXUIElementPerformAction(menu, kAXCancelAction);
        } else {
            // Dock implementations that omit AXCancel still handle Escape in the Dock itself.
            pid_t pid = 0;
            if (AXUIElementGetPid(menu, &pid) == kAXErrorSuccess && pid > 0) {
                for (int down = 1; down >= 0; --down) {
                    CGEventRef event = CGEventCreateKeyboardEvent(NULL, 53, down != 0);
                    if (event) {
                        CGEventPostToPid(pid, event);
                        CFRelease(event);
                    }
                }
            }
        }
    }
    self.menu = nil;
    self.token = nil;
    self.actions = nil;
}

- (void)expire {
    if (self.menu && NSProcessInfo.processInfo.systemUptime >= self.expires) [self finish:YES];
}

- (void)append:(NSArray *)children parent:(NSUInteger)parent depth:(NSUInteger)depth
          rows:(NSMutableString *)rows {
    if (depth > 5) return;
    for (id object in children) {
        if (self.nextRow >= 180 || rows.length >= 24000) return;
        AXUIElementRef item = Element(object);
        NSString *role = Role(item);
        if ([role isEqualToString:@"AXMenu"]) {
            [self append:Children(item) parent:parent depth:depth rows:rows];
            continue;
        }
        if (![role isEqualToString:@"AXMenuItem"]) continue;
        NSString *title = Title(item);
        NSArray *children = Children(item);
        BOOL enabled = [Attribute(item, kAXEnabledAttribute) boolValue];
        NSUInteger idNumber = ++self.nextRow;
        if (!title.length && !enabled) {
            [rows appendFormat:@"%lu\t%lu\t4\t\n", idNumber, parent];
            continue;
        }
        if (!title.length) continue;
        NSUInteger flags = enabled ? 0 : 1;
        if (String(Attribute(item, kAXMenuItemMarkCharAttribute)).length) flags |= 2;
        if (title.length > 240) title = [title substringWithRange:[title rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 240)]];
        [rows appendFormat:@"%lu\t%lu\t%lu\t%@\n", idNumber, parent, flags, title];
        if (children.count) {
            [self append:children parent:idNumber depth:depth + 1 rows:rows];
        } else if (enabled && HasAction(item, kAXPressAction)) {
            self.actions[@(idNumber)] = object;
        }
    }
}

- (NSString *)open:(NSString *)bundle {
    [self finish:YES];
    NSRunningApplication *dock = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.dock"].firstObject;
    if (!dock) return @"ERR\tdock-offline\n";
    id dockElement = CFBridgingRelease(AXUIElementCreateApplication(dock.processIdentifier));
    AXUIElementSetMessagingTimeout(Element(dockElement), 0.35);
    NSURL *url = [[NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:bundle] URLByResolvingSymlinksInPath];
    id item = FindDockItem(Element(dockElement), bundle, url, 4);
    if (!item) return @"ERR\titem-unavailable\n";
    AXError shown = AXUIElementPerformAction(Element(item), kAXShowMenuAction);
    if (shown != kAXErrorSuccess && shown != kAXErrorCannotComplete)
        return [NSString stringWithFormat:@"ERR\tmenu-unavailable\t%d\n", shown];
    for (NSUInteger attempt = 0; attempt < 12 && !self.menu; ++attempt) {
        NSUInteger budget = 128;
        self.menu = FindMenu(Element(item), 3, &budget);
        if (!self.menu) self.menu = FindMenu(Element(dockElement), 5, &budget);
        if (!self.menu) [NSThread sleepForTimeInterval:0.035];
    }
    if (!self.menu) return @"ERR\tmenu-unreadable\n";
    self.token = NSUUID.UUID.UUIDString;
    self.actions = [NSMutableDictionary dictionary];
    self.nextRow = 0;
    self.expires = NSProcessInfo.processInfo.systemUptime + 45;
    NSMutableString *result = [NSMutableString stringWithFormat:@"OK\t%@\n", self.token];
    [self append:Children(Element(self.menu)) parent:0 depth:1 rows:result];
    if (!self.actions.count) {
        [self finish:YES];
        return @"ERR\tmenu-empty\n";
    }
    return result;
}

- (NSString *)handle:(NSString *)request {
    [self expire];
    if ([request isEqualToString:@"STATUS"])
        return AXIsProcessTrusted() ? @"OK\tready\n" : @"ERR\taccessibility\n";
    if (!AXIsProcessTrusted()) return @"ERR\taccessibility\n";
    NSArray<NSString *> *parts = [request componentsSeparatedByString:@" "];
    NSString *command = parts.firstObject;
    if (parts.count == 7 && [command isEqualToString:@"PLACE"]) return PlaceWindow(parts);
    if (parts.count == 2 && [command isEqualToString:@"LIST"]) {
        NSString *bundle = parts[1];
        NSCharacterSet *valid = [NSCharacterSet characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_"];
        if (!bundle.length || bundle.length > 160 || [bundle rangeOfCharacterFromSet:valid.invertedSet].location != NSNotFound)
            return @"ERR\trequest\n";
        return [self open:bundle];
    }
    if (parts.count < 2 || !self.token || ![parts[1] isEqualToString:self.token]) return @"ERR\tstale\n";
    if (parts.count == 2 && [command isEqualToString:@"CANCEL"]) {
        [self finish:YES];
        return @"OK\tcancelled\n";
    }
    if (parts.count == 3 && [command isEqualToString:@"ACT"]) {
        NSScanner *scanner = [NSScanner scannerWithString:parts[2]];
        NSInteger number = 0;
        if (![scanner scanInteger:&number] || !scanner.isAtEnd || number < 1) return @"ERR\trequest\n";
        AXUIElementRef item = Element(self.actions[@(number)]);
        AXUIElementRef menu = Element(self.menu);
        if (!item || !menu || !BelongsToMenu(item, menu) || ![Attribute(item, kAXEnabledAttribute) boolValue])
            return @"ERR\tstale\n";
        AXError outcome = AXUIElementPerformAction(item, kAXPressAction);
        [self finish:outcome != kAXErrorSuccess && outcome != kAXErrorCannotComplete];
        return outcome == kAXErrorSuccess ? @"OK\texecuted\n" :
            [NSString stringWithFormat:@"ERR\taction\t%d\n", outcome];
    }
    return @"ERR\trequest\n";
}

@end

static void Serve(int listener) {
    DockBridge *bridge = [DockBridge new];
    for (;;) @autoreleasepool {
        fd_set descriptors;
        FD_ZERO(&descriptors);
        FD_SET(listener, &descriptors);
        struct timeval wait = {1, 0};
        int ready = select(listener + 1, &descriptors, NULL, NULL, &wait);
        [bridge expire];
        if (ready <= 0) continue;
        int client = accept(listener, NULL, NULL);
        if (client < 0) continue;
        uid_t uid = (uid_t)-1;
        gid_t gid = (gid_t)-1;
        if (getpeereid(client, &uid, &gid) != 0 || uid != getuid()) {
            close(client);
            continue;
        }
        int enabled = 1;
        struct timeval timeout = {1, 0};
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled));
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
        char line[256];
        size_t used = 0;
        while (used + 1 < sizeof(line)) {
            ssize_t count = read(client, line + used, sizeof(line) - used - 1);
            if (count <= 0) break;
            used += (size_t)count;
            if (memchr(line, '\n', used)) break;
        }
        char *end = memchr(line, '\n', used);
        NSString *request = end ? [[NSString alloc] initWithBytes:line length:(size_t)(end - line)
                                                        encoding:NSUTF8StringEncoding] : nil;
        NSString *reply = request ? [bridge handle:request] : @"ERR\trequest\n";
        NSData *bytes = [reply dataUsingEncoding:NSUTF8StringEncoding];
        size_t sent = 0;
        while (sent < bytes.length) {
            ssize_t count = write(client, (const char *)bytes.bytes + sent, bytes.length - sent);
            if (count <= 0) break;
            sent += (size_t)count;
        }
        close(client);
    }
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        if (argc == 2 && strcmp(argv[1], "--status") == 0) {
            puts(AXIsProcessTrusted() ? "OK\tready" : "ERR\taccessibility");
            return 0;
        }
        if (argc == 2 && strcmp(argv[1], "--request-access") == 0) {
            AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{
                (__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES
            });
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:3]];
            return 0;
        }
        if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:kIdentifier]) return 1;
        NSString *directory = [NSHomeDirectory() stringByAppendingPathComponent:kDirectory];
        NSString *path = [directory stringByAppendingPathComponent:@"control.sock"];
        struct stat state;
        if (lstat(directory.fileSystemRepresentation, &state) != 0 || !S_ISDIR(state.st_mode) ||
            state.st_uid != getuid() || (state.st_mode & 0077) != 0) return 2;
        struct sockaddr_un address = {0};
        address.sun_family = AF_UNIX;
        if (strlcpy(address.sun_path, path.fileSystemRepresentation, sizeof(address.sun_path)) >= sizeof(address.sun_path)) return 3;
        address.sun_len = SUN_LEN(&address);
        int listener = socket(AF_UNIX, SOCK_STREAM, 0);
        if (listener < 0) return 4;
        if (lstat(address.sun_path, &state) == 0) {
            if (!S_ISSOCK(state.st_mode) || state.st_uid != getuid()) return 5;
            int probe = socket(AF_UNIX, SOCK_STREAM, 0);
            if (probe < 0) return 6;
            int connected = connect(probe, (struct sockaddr *)&address, address.sun_len);
            int error = errno;
            close(probe);
            if (connected == 0 || error != ECONNREFUSED || unlink(address.sun_path) != 0) return 7;
        }
        umask(077);
        if (bind(listener, (struct sockaddr *)&address, address.sun_len) != 0 || listen(listener, 6) != 0) return 8;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ Serve(listener); });
        [app run];
    }
    return 0;
}
