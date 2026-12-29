// Narrow ScreenCaptureKit bridge. Blood owns consent, session state and files.
// All access to active, the converters and the FIFOs uses the same serial queue.
#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

enum { Rate = 16000, Capacity = 4 * Rate, Mic = 0, Remote = 1 };
typedef struct {
    int16_t samples[Capacity];
    int64_t end;
    BOOL seen;
} Track;

static dispatch_queue_t captureQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("local.tape.capture", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static BOOL authorized(void) {
    return [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio] == AVAuthorizationStatusAuthorized
        && CGPreflightScreenCaptureAccess();
}

@interface TapeCapture : NSObject <SCStreamOutput, SCStreamDelegate> {
    SCStream *_stream;
    NSRunningApplication *_app;
    AVCaptureDevice *_mic;
    AVAudioConverter *_converter[2];
    Track _track[2];
    int64_t _cursor, _resume;
    double _deadline;
    BOOL _paused;
}
- (void)prepare:(NSRunningApplication *)app microphone:(AVCaptureDevice *)mic;
- (void)shutdown;
- (void)pause:(BOOL)pause;
- (int)read:(unsigned char *)mic remote:(unsigned char *)remote frames:(size_t)count;
@end

static TapeCapture *active;

@implementation TapeCapture

- (void)shutdown {
    if (active != self) return;
    SCStream *stream = _stream;
    _stream = nil;
    active = nil;
    [stream stopCaptureWithCompletionHandler:nil];
}

- (void)prepare:(NSRunningApplication *)app microphone:(AVCaptureDevice *)mic {
    _app = app;
    _mic = mic;
    _cursor = -1;
    _deadline = NSProcessInfo.processInfo.systemUptime + 15;
    [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:NO
        completionHandler:^(SCShareableContent *content, NSError *error) {
        dispatch_async(captureQueue(), ^{
            if (active != self) return;
            SCDisplay *display = content.displays.firstObject;
            SCRunningApplication *target = nil;
            for (SCRunningApplication *running in content.applications) {
                if (![running.bundleIdentifier isEqualToString:app.bundleIdentifier]) continue;
                if (target || running.processID != app.processIdentifier) { [self shutdown]; return; }
                target = running;
            }
            if (error || !target || !display || app.terminated || !mic.connected || !authorized()) {
                [self shutdown];
                return;
            }
            // An empty exclusion list would capture all applications. Only use inclusion.
            SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:display
                includingApplications:@[target] exceptingWindows:@[]];
            SCStreamConfiguration *cfg = [SCStreamConfiguration new];
            cfg.capturesAudio = YES;
            cfg.excludesCurrentProcessAudio = YES;
            cfg.sampleRate = 48000;
            cfg.channelCount = 1;
            cfg.captureMicrophone = YES;
            cfg.microphoneCaptureDeviceID = mic.uniqueID;
            cfg.width = cfg.height = 2;
            cfg.minimumFrameInterval = CMTimeMake(1, 1);
            SCStream *stream = [[SCStream alloc] initWithFilter:filter configuration:cfg delegate:self];
            self->_stream = stream;
            if (![stream addStreamOutput:self type:SCStreamOutputTypeAudio sampleHandlerQueue:captureQueue() error:nil]
                || ![stream addStreamOutput:self type:SCStreamOutputTypeMicrophone sampleHandlerQueue:captureQueue() error:nil]) {
                [self shutdown];
                return;
            }
            [stream startCaptureWithCompletionHandler:^(NSError *failure) {
                dispatch_async(captureQueue(), ^{
                    // A queued start may finish after stop or after a new session starts.
                    if (failure) [self shutdown];
                    else if (active != self) [stream stopCaptureWithCompletionHandler:nil];
                });
            }];
        });
    }];
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    dispatch_async(captureQueue(), ^{ [self shutdown]; });
}

- (void)pause:(BOOL)pause {
    if (_paused == pause) return;
    _paused = pause;
    _cursor = -1;
    memset(_track, 0, sizeof _track);
    _converter[Mic] = _converter[Remote] = nil;
    if (!pause) {
        // Exclude callbacks queued by the OS during the pause.
        CMClockRef clock = _stream.synchronizationClock;
        if (!clock) { [self shutdown]; return; }
        CMTime now = CMClockGetTime(clock);
        if (!CMTIME_IS_NUMERIC(now)) { [self shutdown]; return; }
        _resume = CMTimeConvertScale(now, Rate, kCMTimeRoundingMethod_RoundTowardPositiveInfinity).value;
        _deadline = NSProcessInfo.processInfo.systemUptime + 4;
    }
}

// SCStream's microphone uses the hardware format, independently of cfg.sampleRate.
- (AVAudioPCMBuffer *)convert:(CMSampleBufferRef)sample index:(int)index {
    CMAudioFormatDescriptionRef desc = CMSampleBufferGetFormatDescription(sample);
    const AudioStreamBasicDescription *asbd = desc ? CMAudioFormatDescriptionGetStreamBasicDescription(desc) : NULL;
    CMItemCount n = CMSampleBufferGetNumSamples(sample);
    if (!asbd || asbd->mFormatID != kAudioFormatLinearPCM || !isfinite(asbd->mSampleRate)
        || asbd->mSampleRate < 8000 || asbd->mSampleRate > 192000 || n < 1 || n > asbd->mSampleRate
        || !asbd->mChannelsPerFrame || asbd->mChannelsPerFrame > 2) return nil;
    AVAudioFormat *format = [[AVAudioFormat alloc] initWithStreamDescription:asbd];
    if (!format) return nil;
    AVAudioConverter *converter = _converter[index];
    if (!converter) {
        AVAudioFormat *dest = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatInt16
            sampleRate:Rate channels:1 interleaved:YES];
        converter = [[AVAudioConverter alloc] initFromFormat:format toFormat:dest];
        if (!converter) return nil;
        converter.primeMethod = AVAudioConverterPrimeMethod_None;
        _converter[index] = converter;
    } else if (![converter.inputFormat isEqual:format]) return nil;
    AVAudioPCMBuffer *input = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:(AVAudioFrameCount)n];
    if (!input) return nil;
    input.frameLength = (AVAudioFrameCount)n;
    if (CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, 0, (int32_t)n, input.mutableAudioBufferList)) return nil;
    AVAudioFrameCount capacity = (AVAudioFrameCount)ceil(n * Rate / asbd->mSampleRate) + 128;
    AVAudioPCMBuffer *out = [[AVAudioPCMBuffer alloc] initWithPCMFormat:converter.outputFormat frameCapacity:capacity];
    if (!out) return nil;
    __block BOOL supplied = NO;
    AVAudioConverterOutputStatus status = [converter convertToBuffer:out error:nil
        withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount wanted, AVAudioConverterInputStatus *state) {
        (void)wanted;
        if (supplied) { *state = AVAudioConverterInputStatus_NoDataNow; return nil; }
        supplied = YES;
        *state = AVAudioConverterInputStatus_HaveData;
        return input;
    }];
    return status == AVAudioConverterOutputStatus_Error ? nil : out;
}

- (BOOL)append:(AVAudioPCMBuffer *)pcm index:(int)index start:(int64_t)pts {
    if (_cursor < 0) _cursor = _track[Mic].end = _track[Remote].end = pts;
    Track *track = &_track[index];
    int64_t end = pts + pcm.frameLength;
    // Keep both streams on the same presentation timeline. Trim overlaps and
    // pad short gaps. Fail closed on discontinuities or a stalled reader.
    if (end <= track->end) return !track->seen;
    if (end - _cursor > Capacity || pts - track->end > Rate / 4) return NO;
    while (track->end < pts) track->samples[track->end++ % Capacity] = 0;
    const int16_t *src = pcm.int16ChannelData[0];
    for (; track->end < end; track->end++)
        track->samples[track->end % Capacity] = src[track->end - pts];
    track->seen = YES;
    return YES;
}

- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sample ofType:(SCStreamOutputType)type {
    @autoreleasepool {
        if (active != self || _paused || stream != _stream) return;
        if (type != SCStreamOutputTypeAudio && type != SCStreamOutputTypeMicrophone) return;
        CMTime time = CMSampleBufferGetPresentationTimeStamp(sample);
        if (!CMSampleBufferDataIsReady(sample) || !CMTIME_IS_NUMERIC(time)) { [self shutdown]; return; }
        int64_t pts = CMTimeConvertScale(time, Rate, kCMTimeRoundingMethod_Default).value;
        if (pts < 0 || pts > INT64_MAX - Capacity) { [self shutdown]; return; }
        if (pts < _resume) return;
        int i = type == SCStreamOutputTypeAudio ? Remote : Mic;
        AVAudioPCMBuffer *pcm = [self convert:sample index:i];
        if (!pcm || (pcm.frameLength && ![self append:pcm index:i start:pts])) [self shutdown];
    }
}

- (int)read:(unsigned char *)mic remote:(unsigned char *)remote frames:(size_t)count {
    double now = NSProcessInfo.processInfo.systemUptime;
    if (_app.terminated || !_mic.connected || (!_paused && now > _deadline)) {
        [self shutdown];
        return -1;
    }
    if (_paused || !_track[Mic].seen || !_track[Remote].seen) return 0;
    size_t ready = (size_t)(MIN(_track[Mic].end, _track[Remote].end) - _cursor);
    size_t frames = MIN(count, ready);
    if (frames) _deadline = now + 4;
    for (size_t at = 0; at < frames;) {
        size_t pos = _cursor % Capacity;
        size_t n = MIN(frames - at, Capacity - pos);
        memcpy(mic + 2 * at, _track[Mic].samples + pos, 2 * n);
        memcpy(remote + 2 * at, _track[Remote].samples + pos, 2 * n);
        at += n;
        _cursor += n;
    }
    return (int)frames;
}
@end

int tape_capture_start(const char *bundle, size_t len) {
    @autoreleasepool {
        if (!bundle || !len || len > 255 || !authorized()) return 0;
        NSString *identifier = [[NSString alloc] initWithBytes:bundle length:len encoding:NSUTF8StringEncoding];
        if (!identifier.length) return 0;
        NSArray<NSRunningApplication *> *apps = [NSRunningApplication runningApplicationsWithBundleIdentifier:identifier];
        if (apps.count != 1 || apps.firstObject.processIdentifier <= 0 ||
            apps.firstObject.processIdentifier == getpid()) return 0;
        AVCaptureDevice *mic = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeAudio];
        if (!mic.connected || !mic.uniqueID.length) return 0;
        __block int started = 0;
        dispatch_sync(captureQueue(), ^{
            if (active) return;
            active = [TapeCapture new];
            [active prepare:apps.firstObject microphone:mic];
            started = 1;
        });
        return started;
    }
}

int tape_capture_read(unsigned char *mic, size_t ml, unsigned char *remote, size_t rl) {
    __block int frames = -1;
    dispatch_sync(captureQueue(), ^{
        @autoreleasepool {
            if (!mic || !remote || ml < 2 || rl < 2) [active shutdown];
            else if (active) frames = [active read:mic remote:remote frames:MIN(ml, rl) / 2];
        }
    });
    return frames;
}

void tape_capture_pause(bool pause) {
    dispatch_sync(captureQueue(), ^{ [active pause:pause]; });
}

void tape_capture_stop(void) {
    dispatch_sync(captureQueue(), ^{ [active shutdown]; });
}
