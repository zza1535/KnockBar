#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <MediaPlayer/MediaPlayer.h>

// A private in-memory WAV. No file, microphone, network or volume changes.
static NSData *silence(void) {
    const uint32_t rate = 16000, size = 90 * rate * 2;
    NSMutableData *wave = [NSMutableData dataWithLength:44 + size];
    uint8_t *b = wave.mutableBytes;
    memcpy(b, "RIFF", 4);
    memcpy(b + 8, "WAVEfmt ", 8);
    memcpy(b + 36, "data", 4);
    OSWriteLittleInt32(b, 4, size + 36);
    OSWriteLittleInt32(b, 16, 16);
    OSWriteLittleInt16(b, 20, 1);
    OSWriteLittleInt16(b, 22, 1);
    OSWriteLittleInt32(b, 24, rate);
    OSWriteLittleInt32(b, 28, 2 * rate);
    OSWriteLittleInt16(b, 32, 2);
    OSWriteLittleInt16(b, 34, 16);
    OSWriteLittleInt32(b, 40, size);
    return wave;
}

@interface SilentPlayer : NSObject <NSApplicationDelegate>
@property(nonatomic, strong) AVAudioPlayer *audio;
@property(nonatomic, strong) NSArray<MPRemoteCommand *> *commands;
@property(nonatomic, assign) BOOL done;
@end

@implementation SilentPlayer
- (void)publish {
    MPNowPlayingInfoCenter *info = MPNowPlayingInfoCenter.defaultCenter;
    info.nowPlayingInfo = @{
        MPMediaItemPropertyTitle: @"KnockBar Silent Test",
        MPMediaItemPropertyPlaybackDuration: @(self.audio.duration),
        MPNowPlayingInfoPropertyElapsedPlaybackTime: @(self.audio.currentTime),
        MPNowPlayingInfoPropertyPlaybackRate: self.audio.playing ? @1.0 : @0.0,
        MPNowPlayingInfoPropertyDefaultPlaybackRate: @1.0,
        MPNowPlayingInfoPropertyIsLiveStream: @NO,
        MPNowPlayingInfoPropertyExternalContentIdentifier: @"local.knockbar.test.player.silence",
        MPNowPlayingInfoPropertyMediaType: @(MPNowPlayingInfoMediaTypeAudio)
    };
    info.playbackState = self.audio.playing ? MPNowPlayingPlaybackStatePlaying : MPNowPlayingPlaybackStatePaused;
}

- (MPRemoteCommandHandlerStatus)handle:(MPRemoteCommandEvent *)event {
    MPRemoteCommandCenter *cc = MPRemoteCommandCenter.sharedCommandCenter;
    if (event.command == cc.skipForwardCommand || event.command == cc.skipBackwardCommand) {
        if (![event isKindOfClass:MPSkipIntervalCommandEvent.class]) return MPRemoteCommandHandlerStatusCommandFailed;
        double step = ((MPSkipIntervalCommandEvent *)event).interval;
        if (!isfinite(step) || step <= 0) return MPRemoteCommandHandlerStatusCommandFailed;
        if (event.command == cc.skipBackwardCommand) step = -step;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.done || !self.audio.playing) return;
            double before = self.audio.currentTime;
            self.audio.currentTime = fmax(0, fmin(self.audio.duration, before + step));
            double after = self.audio.currentTime;
            printf("POSITION %.6f %.6f\n", before, after);
            [self publish];
        });
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.done) return;
            if (event.command == cc.playCommand ||
                (event.command == cc.togglePlayPauseCommand && !self.audio.playing)) [self.audio play];
            else [self.audio pause];
            [self publish];
        });
    }
    return MPRemoteCommandHandlerStatusSuccess;
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    self.audio = [[AVAudioPlayer alloc] initWithData:silence() error:nil];
    if (![self.audio prepareToPlay]) { [NSApp terminate:nil]; return; }
    self.audio.currentTime = 37;
    MPRemoteCommandCenter *cc = MPRemoteCommandCenter.sharedCommandCenter;
    self.commands = @[cc.playCommand, cc.pauseCommand, cc.togglePlayPauseCommand,
                      cc.skipForwardCommand, cc.skipBackwardCommand];
    for (MPRemoteCommand *command in self.commands) {
        command.enabled = YES;
        [command addTarget:self action:@selector(handle:)];
    }
    if (![self.audio play]) { [NSApp terminate:nil]; return; }
    [self publish];
    printf("READY %d\n", getpid());
    NSString *stop = NSProcessInfo.processInfo.environment[@"KNOCKBAR_PLAYER_STOP"];
    // Stop even if the runner is interrupted or its parent is killed.
    double expiry = NSProcessInfo.processInfo.systemUptime + 15;
    [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer) {
        if (NSProcessInfo.processInfo.systemUptime < expiry &&
            ![NSFileManager.defaultManager fileExistsAtPath:stop]) return;
        [timer invalidate];
        [self cleanup];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            [NSApp terminate:nil];
        });
    }];
}

- (void)cleanup {
    if (self.done) return;
    self.done = YES;
    for (MPRemoteCommand *command in self.commands) {
        [command removeTarget:self];
        command.enabled = NO;
    }
    [self.audio stop];
    MPNowPlayingInfoCenter.defaultCenter.playbackState = MPNowPlayingPlaybackStateStopped;
    MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo = nil;
}
- (void)applicationWillTerminate:(NSNotification *)notification { [self cleanup]; }
@end

int main(void) {
    @autoreleasepool {
        if (!getenv("KNOCKBAR_PLAYER_STOP")) return 1;
        setbuf(stdout, NULL);
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        __attribute__((objc_precise_lifetime)) SilentPlayer *player = [SilentPlayer new];
        app.delegate = player;
        [app run];
    }
    return 0;
}
