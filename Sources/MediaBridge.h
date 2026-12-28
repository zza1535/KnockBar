#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
typedef NS_ENUM(NSInteger, KBDelivery) {
    KBDeliveryUncertain,
    KBDeliveryAccepted,
    KBDeliveryRejected
};

// An immutable, short-lived reference to a single playback destination.
NS_SWIFT_SENDABLE
@interface KBMediaSession : NSObject
@property(nonatomic,readonly) pid_t pid;
@property(nonatomic,readonly,copy) NSString *bundle;
+ (nullable instancetype)current NS_SWIFT_NAME(current());
- (BOOL)isCurrent;
- (KBDelivery)skipBy:(double)seconds NS_SWIFT_NAME(skip(by:));
- (KBDelivery)jumpTo:(double)seconds NS_SWIFT_NAME(jump(to:));
@end
NS_ASSUME_NONNULL_END
