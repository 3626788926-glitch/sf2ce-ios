#import <Foundation/Foundation.h>
#include <stdint.h>

@interface CoreBridge : NSObject

@property (nonatomic, readonly) int videoWidth;
@property (nonatomic, readonly) int videoHeight;
@property (nonatomic, readonly) double sampleRate;
@property (nonatomic, readonly) const uint32_t *rgba;

+ (instancetype)shared;
- (BOOL)startWithRomPath:(NSString *)romPath systemDir:(NSString *)sysDir saveDir:(NSString *)saveDir;
- (void)runFrame;
- (NSUInteger)readAudio:(int16_t *)buf maxFrames:(NSUInteger)frames;
- (void)setPad:(uint16_t)bits;

@end
