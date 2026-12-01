#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// AVAudioEngine reports some failures (format mismatches, device changes) by raising
/// Objective-C exceptions, which Swift cannot catch. This turns them into Swift errors.
@interface MRObjC : NSObject
+ (BOOL)tryBlock:(void (NS_NOESCAPE ^)(void))block error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(catching(_:));
@end

NS_ASSUME_NONNULL_END
