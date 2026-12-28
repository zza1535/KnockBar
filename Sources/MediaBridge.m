#import "MediaBridge.h"
#import <dlfcn.h>
#import <math.h>

// This optional system interface can address the current media player, but
// does not require the player's title, artwork, playback queue or history.
@interface NSObject (KBPlaybackAccess)
+ (id)localNowPlayingPlayerPath;
- (id)client;
- (pid_t)processIdentifier;
- (NSString *)bundleIdentifier;
- (instancetype)initWithPlayerPath:(id)path;
- (void)sendCommand:(uint32_t)command options:(NSDictionary *)options
              queue:(dispatch_queue_t)queue completion:(void (^)(NSObject *))completion;
- (NSError *)error;
- (uint32_t)sendError;
@end

static NSString *intervalKey, *positionKey;
static Class requests(void) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote",
                              RTLD_LOCAL | RTLD_NOW);
        if (!handle) return;
        CFStringRef *key = dlsym(handle,"kMRMediaRemoteOptionSkipInterval");
        if (!key || !*key) return;
        intervalKey = [(__bridge NSString *)*key copy];
        CFStringRef *position = dlsym(handle, "kMRMediaRemoteOptionPlaybackPosition");
        if (position && *position) positionKey = [(__bridge NSString *)*position copy];
        Class candidate = NSClassFromString(@"MRNowPlayingRequest");
        if ([candidate respondsToSelector:@selector(localNowPlayingPlayerPath)] &&
            [candidate instancesRespondToSelector:@selector(initWithPlayerPath:)] &&
            [candidate instancesRespondToSelector:@selector(sendCommand:options:queue:completion:)]) cls = candidate;
    });
    return cls;
}

@implementation KBMediaSession {
    NSObject *_path;
}
+ (instancetype)current {
    @try {
        NSObject *path = [requests() localNowPlayingPlayerPath];
        NSObject *client = [path client];
        NSString *bundle = [client bundleIdentifier];
        pid_t pid = [client processIdentifier];
        if (pid <= 0 || ![bundle isKindOfClass:NSString.class] || !bundle.length) return nil;
        KBMediaSession *session = [KBMediaSession new];
        session->_path = path;
        session->_pid = pid;
        session->_bundle = [bundle copy];
        return session;
    } @catch (NSException *exception) { return nil; }
}
- (BOOL)isCurrent {
    @try {
        NSObject *path = [requests() localNowPlayingPlayerPath];
        return [_path isEqual:path] && [[path client] processIdentifier] == _pid;
    } @catch (NSException *exception) { return NO; }
}
// Never retry timeouts. A delayed acknowledgement may arrive after a
// player has already moved. Only an explicit refusal permits another route.
- (KBDelivery)send:(uint32_t)command options:(NSDictionary *)options {
    if (NSThread.isMainThread || !self.isCurrent) return KBDeliveryUncertain;
    @try {
        NSObject *request = [[requests() alloc] initWithPlayerPath:_path];
        if (!request) return KBDeliveryUncertain;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block KBDelivery receipt = KBDeliveryUncertain;
        [request sendCommand:command options:options
                       queue:dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0)
                  completion:^(NSObject *result) {
            @try {
                if (result && ![result error] && [result sendError] == 0)
                    receipt = KBDeliveryAccepted;
                else if (result && [result sendError] != 0)
                    receipt = KBDeliveryRejected;
            } @catch (NSException *exception) { receipt = KBDeliveryUncertain; }
            dispatch_semaphore_signal(done);
        }];
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 650 * NSEC_PER_MSEC)))
            return KBDeliveryUncertain;
        return receipt;
    } @catch (NSException *exception) { return KBDeliveryUncertain; }
}
- (KBDelivery)skipBy:(double)seconds {
    if (!intervalKey || !isfinite(seconds) || fabs(seconds) < 0.5 || fabs(seconds) > 120)
        return KBDeliveryUncertain;
    return [self send:seconds > 0 ? 17 : 18 options:@{intervalKey:@(fabs(seconds))}];
}
- (KBDelivery)jumpTo:(double)seconds {
    if (!positionKey) return KBDeliveryRejected;
    if (!isfinite(seconds) || seconds < 0) return KBDeliveryUncertain;
    return [self send:24 options:@{positionKey:@(seconds)}];
}
@end
