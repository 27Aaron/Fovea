#import "FoveaBridge.h"
#import <dlfcn.h>
#import <dispatch/dispatch.h>

static void *FoveaSkyLightHandle(void) {
    static void *handle = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
    });
    return handle;
}

static void *FoveaCoreGraphicsHandle(void) {
    static void *handle = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY);
    });
    return handle;
}

CGError FoveaSLSConfigureDisplayEnabled(CGDisplayConfigRef config, CGDirectDisplayID display, bool enabled) {
    typedef CGError (*Fn)(CGDisplayConfigRef, CGDirectDisplayID, bool);
    static Fn fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *handle = FoveaSkyLightHandle();
        if (handle != NULL) {
            fn = (Fn)dlsym(handle, "SLSConfigureDisplayEnabled");
        }
    });
    if (fn == NULL) {
        return kCGErrorNotImplemented;
    }
    return fn(config, display, enabled);
}

CGError FoveaSLSGetDisplayList(uint32_t maxDisplays, CGDirectDisplayID *displays, uint32_t *displayCount) {
    typedef CGError (*Fn)(uint32_t, CGDirectDisplayID *, uint32_t *);
    static Fn fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *handle = FoveaSkyLightHandle();
        if (handle != NULL) {
            fn = (Fn)dlsym(handle, "SLSGetDisplayList");
        }
    });
    if (fn == NULL) {
        return kCGErrorNotImplemented;
    }
    return fn(maxDisplays, displays, displayCount);
}

io_service_t FoveaCGDisplayIOServicePort(CGDirectDisplayID display) {
    typedef io_service_t (*Fn)(CGDirectDisplayID);
    static Fn fn = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *handle = FoveaCoreGraphicsHandle();
        if (handle != NULL) {
            fn = (Fn)dlsym(handle, "CGDisplayIOServicePort");
        }
    });
    if (fn == NULL) {
        return MACH_PORT_NULL;
    }
    return fn(display);
}
