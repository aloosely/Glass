#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN
@interface GlassSpace : NSObject
@property (nonatomic, readonly) CGDirectDisplayID screenID;
+ (BOOL)isSupported;
- (nullable instancetype)initWithFrequency:(unsigned int)frequency;
- (nullable instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height frequency:(unsigned int)frequency;
@end
NS_ASSUME_NONNULL_END
