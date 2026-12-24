#import "GlassSpace.h"
#import <objc/runtime.h>

// Experimental and deliberately private to the Mac target. Validate the ABI of
// the methods we invoke. No reference to an optional class is linked at startup.
@protocol GlassDisplayABI
@property (nonatomic, copy) NSString *name;
@property (nonatomic) uint32_t vendorID, productID, serialNumber, maxPixelsHigh, maxPixelsWide;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic) CGPoint redPrimary, greenPrimary, bluePrimary, whitePoint;
@property (nonatomic) uint32_t hiDPI;
@property (nonatomic, copy) NSArray *modes;
@property (nonatomic, readonly) uint32_t displayID;
- (instancetype)initWithDescriptor:(id)descriptor;
- (instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height refreshRate:(double)hz;
- (BOOL)applySettings:(id)settings;
@end

static BOOL matches(Class cls, SEL sel, const char *encoding) {
    Method method = class_getInstanceMethod(cls, sel);
    return method && !strcmp(method_getTypeEncoding(method), encoding);
}
@implementation GlassSpace {
    id<GlassDisplayABI> _display;
}
+ (BOOL)isSupported {
    Class display = NSClassFromString(@"CGVirtualDisplay");
    Class setup = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class settings = NSClassFromString(@"CGVirtualDisplaySettings");
    Class mode = NSClassFromString(@"CGVirtualDisplayMode");
    if (!display || !setup || !settings || !mode) return NO;
    for (NSString *name in @[@"setVendorID:",@"setProductID:",@"setSerialNumber:",@"setMaxPixelsHigh:",@"setMaxPixelsWide:"]) {
        if (!matches(setup, NSSelectorFromString(name), "v20@0:8I16")) return NO;
    }
    for (NSString *name in @[@"setWhitePoint:",@"setBluePrimary:",@"setRedPrimary:",@"setGreenPrimary:"]) {
        if (!matches(setup,NSSelectorFromString(name),"v32@0:8{CGPoint=dd}16")) return NO;
    }
    return matches(setup,@selector(setQueue:),"v24@0:8@16")
        && matches(setup,@selector(setName:),"v24@0:8@16")
        && matches(setup,@selector(setSizeInMillimeters:),"v32@0:8{CGSize=dd}16")
        && matches(mode,@selector(initWithWidth:height:refreshRate:),"@32@0:8I16I20d24")
        && matches(settings,@selector(setHiDPI:),"v20@0:8I16")
        && matches(settings,@selector(setModes:),"v24@0:8@16")
        && matches(display,@selector(displayID),"I16@0:8")
        && matches(display,@selector(initWithDescriptor:),"@24@0:8@16")
        && matches(display,@selector(applySettings:),"B24@0:8@16");
}
- (instancetype)initWithFrequency:(unsigned int)hz {
    return [self initWithWidth:1210 height:834 frequency:hz];
}
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height frequency:(unsigned int)hz {
    self = [super init];
    if (!self || ![GlassSpace isSupported] || (hz != 60 && hz != 120)) return nil;
    if (width < 640 || width > 2048 || height < 480 || height > 1600) return nil;
    @try {
        id<GlassDisplayABI> setup = [NSClassFromString(@"CGVirtualDisplayDescriptor") new];
        setup.name = @"Glass · iPad";
        setup.queue = dispatch_get_main_queue();
        setup.vendorID = 0x474C;
        setup.productID = 0x4153;
        setup.serialNumber = 0x53495044;
        setup.sizeInMillimeters = CGSizeMake(233,161);
        setup.maxPixelsWide = width * 2;
        setup.maxPixelsHigh = height * 2;
        setup.whitePoint = CGPointMake(.3127,.329);
        setup.redPrimary = CGPointMake(.64,.33);
        setup.greenPrimary = CGPointMake(.30,.60);
        setup.bluePrimary = CGPointMake(.15,.06);
        id<GlassDisplayABI> settings = [NSClassFromString(@"CGVirtualDisplaySettings") new];
        settings.hiDPI = 1;
        id<GlassDisplayABI> modeClass = [NSClassFromString(@"CGVirtualDisplayMode") alloc];
        id mode = [modeClass initWithWidth:width height:height refreshRate:hz];
        if (!mode) return nil;
        settings.modes = @[mode];
        id<GlassDisplayABI> displayClass = [NSClassFromString(@"CGVirtualDisplay") alloc];
        _display = [displayClass initWithDescriptor:setup];
        if (!_display || ![_display applySettings:settings] || !_display.displayID) return nil;
        _screenID = _display.displayID;
    } @catch (NSException *exception) { return nil; }
    return self;
}
@end
