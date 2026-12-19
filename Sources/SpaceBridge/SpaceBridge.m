#import "SpaceBridge.h"
#import <dlfcn.h>
#import <objc/runtime.h>

// Keep the private selectors and their ABI here. Neither framework is linked
// into the executable, so a macOS update can remove either one without
// preventing the CLI (including uninstall) from launching.
@protocol WallpaperClient
- (NSURL *)imageURLForSpace:(NSString *)space displayID:(uint32_t)displayID error:(NSError **)error;
- (BOOL)setImageURL:(NSURL *)url forSpace:(NSString *)space displayID:(uint32_t)displayID
            options:(NSUInteger)options error:(NSError **)error;
@end

static BOOL matchesSignature(Class cls, SEL selector) {
    Method method = class_getInstanceMethod(cls, selector);
    struct objc_method_description expected =
        protocol_getMethodDescription(@protocol(WallpaperClient), selector, YES, YES);
    return method && expected.types && strcmp(method_getTypeEncoding(method), expected.types) == 0;
}

@implementation LESpaceClient {
    id<WallpaperClient> _client;
}

+ (LESpaceClient *)connect {
    @try {
        // Keep the frameworks loaded for the lifetime of this one-shot process.
        void *sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LOCAL | RTLD_LAZY);
        void *wps = dlopen("/System/Library/PrivateFrameworks/WallpaperServices.framework/WallpaperServices", RTLD_LOCAL | RTLD_LAZY);
        if (!sky || !wps) return nil;
        int (*connection)(void) = dlsym(sky, "SLSMainConnectionID");
        CFArrayRef (*copySpaces)(int) = dlsym(sky, "SLSCopyManagedDisplaySpaces");
        Class cls = NSClassFromString(@"WPSWallpaperServicesClient");
        if (!connection || !copySpaces || !cls ||
            !matchesSignature(cls, @selector(imageURLForSpace:displayID:error:)) ||
            !matchesSignature(cls, @selector(setImageURL:forSpace:displayID:options:error:))) {
            return nil;
        }
        NSArray *displays = CFBridgingRelease(copySpaces(connection()));
        if (![displays isKindOfClass:NSArray.class]) return nil;
        LESpaceClient *service = [self new];
        service->_managedDisplays = displays;
        service->_client = [cls new];
        return service->_client ? service : nil;
    } @catch (NSException *exception) {
        return nil;
    }
}

- (NSURL *)imageForSpace:(NSString *)space displayID:(uint32_t)displayID {
    @try {
        NSURL *url = [_client imageURLForSpace:space displayID:displayID error:NULL];
        return [url isKindOfClass:NSURL.class] ? url : nil;
    } @catch (NSException *exception) {
        return nil;
    }
}

- (BOOL)applyImage:(NSURL *)image toSpace:(NSString *)space displayID:(uint32_t)displayID {
    @try {
        return [_client setImageURL:image forSpace:space displayID:displayID options:0 error:NULL];
    } @catch (NSException *exception) {
        return NO;
    }
}
@end
