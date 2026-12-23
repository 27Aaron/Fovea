#import "TemotoBridge.h"
#import <dlfcn.h>
#import <dispatch/dispatch.h>

static void *TemotoSkyLightHandle(void) {
    static void *handle = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
    });
    return handle;
}

static void *TemotoCoreGraphicsHandle(void) {
    static void *handle = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY);
    });
    return handle;
}

CGError SLSConfigureDisplayEnabled(CGDisplayConfigRef config, CGDirectDisplayID display, bool enabled) {
    typedef CGError (*Fn)(CGDisplayConfigRef, CGDirectDisplayID, bool);
    static Fn fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *handle = TemotoSkyLightHandle();
        if (handle != NULL) {
            fn = (Fn)dlsym(handle, "SLSConfigureDisplayEnabled");
        }
    });
    if (fn == NULL) {
        return kCGErrorNotImplemented;
    }
    return fn(config, display, enabled);
}

CGError SLSGetDisplayList(uint32_t maxDisplays, CGDirectDisplayID *displays, uint32_t *displayCount) {
    typedef CGError (*Fn)(uint32_t, CGDirectDisplayID *, uint32_t *);
    static Fn fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *handle = TemotoSkyLightHandle();
        if (handle != NULL) {
            fn = (Fn)dlsym(handle, "SLSGetDisplayList");
        }
    });
    if (fn == NULL) {
        return kCGErrorNotImplemented;
    }
    return fn(maxDisplays, displays, displayCount);
}

io_service_t TemotoCGDisplayIOServicePort(CGDirectDisplayID display) {
    typedef io_service_t (*Fn)(CGDirectDisplayID);
    static Fn fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *handle = TemotoCoreGraphicsHandle();
        if (handle != NULL) {
            fn = (Fn)dlsym(handle, "CGDisplayIOServicePort");
        }
    });
    if (fn == NULL) {
        return MACH_PORT_NULL;
    }
    return fn(display);
}
