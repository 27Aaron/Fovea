#ifndef FOVEA_BRIDGE_H
#define FOVEA_BRIDGE_H

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/IOKitLib.h>
#import <stdint.h>
#import <stdbool.h>

// Private CoreGraphics struct layout: freq at offset 190, density at 208.
typedef struct {
    uint32_t modeNumber;
    uint32_t flags;
    uint32_t width;
    uint32_t height;
    uint32_t depth;
    uint8_t unknown1[170];
    uint16_t freq;
    uint8_t unknown2[16];
    float density;
} CGSDisplayModeDescription;

_Static_assert(sizeof(CGSDisplayModeDescription) == 212, "CGSDisplayModeDescription must be 212 bytes");

extern CGError CGSGetNumberOfDisplayModes(CGDirectDisplayID display, int32_t * _Nonnull modeCount);
extern CGError CGSGetDisplayModeDescriptionOfLength(CGDirectDisplayID display,
                                                    int32_t index,
                                                    CGSDisplayModeDescription * _Nonnull desc,
                                                    int32_t length);
// First argument is the CGDisplayConfigRef transaction token.
extern CGError CGSConfigureDisplayMode(CGDisplayConfigRef _Nonnull config,
                                       CGDirectDisplayID display,
                                       int32_t modeNumber);

// Resolved dynamically from SkyLight; returns kCGErrorNotImplemented if unavailable.
extern CGError FoveaSLSConfigureDisplayEnabled(CGDisplayConfigRef _Nonnull config,
                                               CGDirectDisplayID display,
                                               bool enabled);
extern CGError FoveaSLSGetDisplayList(uint32_t maxDisplays,
                                      CGDirectDisplayID * _Nullable displays,
                                      uint32_t * _Nullable displayCount);

extern io_service_t FoveaCGDisplayIOServicePort(CGDirectDisplayID display);

#if defined(__arm64__)
typedef struct CF_BRIDGED_TYPE(id) __IOAVService *IOAVServiceRef;

// Both creators return a +1 retained CF object (imported into Swift as Unmanaged<IOAVService>).
extern IOAVServiceRef _Nullable IOAVServiceCreate(CFAllocatorRef _Nullable allocator);
extern IOAVServiceRef _Nullable IOAVServiceCreateWithService(CFAllocatorRef _Nullable allocator,
                                                             io_service_t service);
extern IOReturn IOAVServiceReadI2C(IOAVServiceRef _Nonnull service,
                                   uint32_t chipAddress,
                                   uint32_t offset,
                                   void * _Nonnull outputBuffer,
                                   uint32_t outputBufferSize);
extern IOReturn IOAVServiceWriteI2C(IOAVServiceRef _Nonnull service,
                                    uint32_t chipAddress,
                                    uint32_t dataAddress,
                                    void * _Nonnull inputBuffer,
                                    uint32_t inputBufferSize);
extern IOReturn IOAVServiceCopyEDID(IOAVServiceRef _Nonnull service,
                                    CFDataRef _Nullable * _Nonnull xedid);
#endif

NS_ASSUME_NONNULL_BEGIN

@interface CGVirtualDisplayMode : NSObject

@property (nonatomic, readonly) unsigned int width;
@property (nonatomic, readonly) unsigned int height;
@property (nonatomic, readonly) double refreshRate;

- (instancetype)initWithWidth:(unsigned int)width
                       height:(unsigned int)height
                  refreshRate:(double)refreshRate;

@end

@interface CGVirtualDisplaySettings : NSObject

// 1 enables HiDPI, 0 disables it (matches the runtime unsigned int ABI).
@property (nonatomic) unsigned int hiDPI;
@property (nonatomic) unsigned int rotation;
@property (nonatomic, strong, nullable) NSArray<CGVirtualDisplayMode *> *modes;

@end

@interface CGVirtualDisplayDescriptor : NSObject

@property (nonatomic, strong, nullable) dispatch_queue_t queue;
@property (nonatomic, copy, nullable) NSString *name;
@property (nonatomic) unsigned int maxPixelsWide;
@property (nonatomic) unsigned int maxPixelsHigh;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) uint32_t serialNum;
@property (nonatomic) uint32_t serialNumber;
@property (nonatomic) uint32_t productID;
@property (nonatomic) uint32_t vendorID;
@property (nonatomic) CGPoint redPrimary;
@property (nonatomic) CGPoint greenPrimary;
@property (nonatomic) CGPoint bluePrimary;
@property (nonatomic) CGPoint whitePoint;
@property (nonatomic, copy, nullable) void (^terminationHandler)(id, id _Nullable);

@end

@interface CGVirtualDisplay : NSObject

@property (nonatomic, readonly) CGDirectDisplayID displayID;
@property (nonatomic, readonly) unsigned int hiDPI;
@property (nonatomic, readonly) unsigned int rotation;
@property (nonatomic, readonly, nullable) NSArray<CGVirtualDisplayMode *> *modes;
@property (nonatomic, readonly) uint32_t vendorID;
@property (nonatomic, readonly) uint32_t productID;
@property (nonatomic, readonly) uint32_t serialNum;
@property (nonatomic, readonly) uint32_t serialNumber;
@property (nonatomic, readonly, copy, nullable) NSString *name;
@property (nonatomic, readonly) CGSize sizeInMillimeters;
@property (nonatomic, readonly) unsigned int maxPixelsWide;
@property (nonatomic, readonly) unsigned int maxPixelsHigh;

- (nullable instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;

@end

NS_ASSUME_NONNULL_END

#endif
