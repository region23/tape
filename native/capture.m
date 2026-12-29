// Narrow ScreenCaptureKit bridge. Blood owns consent, session state and files.
// All access to active, the converters and the FIFOs uses the same serial queue.
#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

enum { Rate = 16000, Capacity = 30 * Rate, Mic = 0, Remote = 1,
    Lag = 3 * Rate,   // A track may trail the other by three seconds, then gets silence.
    Jitter = 32,      // Rounding of 16 kHz timestamps and converter latency, 2 ms.
    Gap = Rate / 50   // A 20 ms hole is missing audio, not clock drift.
};
typedef struct {
    int16_t samples[Capacity];
    int64_t end;
    double heard;     // Uptime of the last accepted packet.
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
    SCStreamConfiguration *_config;
    NSRunningApplication *_app;
    AVCaptureDevice *_mic;
    AVAudioConverter *_converter[2];
    Track _track[2];
    int64_t _cursor, _resume, _shift;
    double _deadline, _replug;
    BOOL _paused;
}
- (void)prepare:(NSRunningApplication *)app microphone:(AVCaptureDevice *)mic;
- (void)shutdown;
- (void)pause:(BOOL)pause;
- (int)read:(unsigned char *)mic remote:(unsigned char *)remote frames:(size_t)count;
- (int)missing;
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
    _track[Mic].heard = _track[Remote].heard = _deadline - 15;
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
            self->_config = cfg;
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
    _shift = 0;
    memset(_track, 0, sizeof _track);
    _track[Mic].heard = _track[Remote].heard = NSProcessInfo.processInfo.systemUptime;
    _converter[Mic] = _converter[Remote] = nil;
    if (!pause) {
        // Exclude callbacks queued by the OS during the pause.
        CMClockRef clock = _stream.synchronizationClock;
        if (!clock) { [self shutdown]; return; }
        CMTime now = CMClockGetTime(clock);
        if (!CMTIME_IS_NUMERIC(now)) { [self shutdown]; return; }
        _resume = CMTimeConvertScale(now, Rate, kCMTimeRoundingMethod_RoundTowardPositiveInfinity).value;
        _deadline = NSProcessInfo.processInfo.systemUptime + 15;
    }
}

// SCStream's microphone uses the hardware format, independently of cfg.sampleRate.
- (AVAudioPCMBuffer *)convert:(CMSampleBufferRef)sample index:(int)index {
    CMAudioFormatDescriptionRef desc = CMSampleBufferGetFormatDescription(sample);
    const AudioStreamBasicDescription *asbd = desc ? CMAudioFormatDescriptionGetStreamBasicDescription(desc) : NULL;
    CMItemCount n = CMSampleBufferGetNumSamples(sample);
    if (!asbd || asbd->mFormatID != kAudioFormatLinearPCM || !isfinite(asbd->mSampleRate)
        || asbd->mSampleRate < 8000 || asbd->mSampleRate > 192000 || n < 1 || n > asbd->mSampleRate
        || !asbd->mChannelsPerFrame || asbd->mChannelsPerFrame > 64) return nil;
    BOOL many = asbd->mChannelsPerFrame > 2;
    AVAudioChannelLayout *layout = many ? [AVAudioChannelLayout
        layoutWithLayoutTag:kAudioChannelLayoutTag_DiscreteInOrder | asbd->mChannelsPerFrame] : nil;
    AVAudioFormat *format = [[AVAudioFormat alloc] initWithStreamDescription:asbd channelLayout:layout];
    if (!format) return nil;
    AVAudioConverter *converter = _converter[index];
    // A headset can change its format in the middle of a call.
    if (!converter || ![converter.inputFormat isEqual:format]) {
        AVAudioFormat *dest = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatInt16
            sampleRate:Rate channels:1 interleaved:YES];
        converter = [[AVAudioConverter alloc] initFromFormat:format toFormat:dest];
        if (!converter) return nil;
        converter.primeMethod = AVAudioConverterPrimeMethod_None;
        // Interfaces with many inputs carry the microphone on the first one.
        if (many) converter.channelMap = @[@0];
        _converter[index] = converter;
    }
    AVAudioFrameCount capacity = (AVAudioFrameCount)ceil(n * Rate / asbd->mSampleRate) + 128;
    AVAudioPCMBuffer *out = [[AVAudioPCMBuffer alloc] initWithPCMFormat:converter.outputFormat frameCapacity:capacity];
    if (!out) return nil;
    __block CMItemCount at = 0;
    AVAudioConverterOutputStatus status = [converter convertToBuffer:out error:nil
        withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount wanted, AVAudioConverterInputStatus *state) {
        // The converter ignores anything beyond the requested count, usually 4096.
        AVAudioFrameCount part = (AVAudioFrameCount)MIN(n - at, (CMItemCount)MAX(wanted, 1));
        AVAudioPCMBuffer *input = part ? [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:part] : nil;
        input.frameLength = part;
        if (!input || CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, (int32_t)at, (int32_t)part, input.mutableAudioBufferList)) {
            *state = AVAudioConverterInputStatus_NoDataNow;
            return nil;
        }
        at += part;
        *state = AVAudioConverterInputStatus_HaveData;
        return input;
    }];
    return status == AVAudioConverterOutputStatus_Error ? nil : out;
}

static void silence(Track *track, int64_t end) {
    while (track->end < end) track->samples[track->end++ % Capacity] = 0;
}

// Keep both streams on one presentation timeline. A late start, a hole or a
// stalled device becomes silence on its own track and never ends the meeting.
- (void)append:(AVAudioPCMBuffer *)pcm index:(int)index start:(int64_t)pts {
    if (!pcm.frameLength) return;
    if (_cursor < 0) _cursor = _track[Mic].end = _track[Remote].end = pts;
    Track *track = &_track[index], *other = &_track[!index];
    track->heard = NSProcessInfo.processInfo.systemUptime;
    if (pts + pcm.frameLength - _cursor > Capacity) {
        // The reader is behind: drop this packet. It becomes silence later.
        if (MIN(track->end, other->end) > _cursor) return;
        // Nothing is buffered, so the clock itself jumped, e.g. after sleep.
        int64_t jump = pts - MAX(track->end, other->end);
        _shift += jump;
        pts -= jump;
    }
    const int16_t *src = pcm.int16ChannelData[0];
    int64_t count = pcm.frameLength, skip = 0, drift = pts - track->end;
    if (drift > Gap) silence(track, pts);
    else if (drift < -Gap) skip = -drift;
    // Packets rarely hold a whole number of 16 kHz frames. Join them exactly and
    // let a real clock difference slew by a single sample, without any clicks.
    else if (drift > Jitter) track->samples[track->end++ % Capacity] = src[0];
    else if (drift < -Jitter) skip = 1;
    for (; skip < count; skip++) track->samples[track->end++ % Capacity] = src[skip];
    silence(other, track->end - Lag);
}

- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sample ofType:(SCStreamOutputType)type {
    @autoreleasepool {
        if (active != self || _paused || stream != _stream) return;
        if (type != SCStreamOutputTypeAudio && type != SCStreamOutputTypeMicrophone) return;
        CMTime time = CMSampleBufferGetPresentationTimeStamp(sample);
        if (!CMSampleBufferDataIsReady(sample) || !CMTIME_IS_NUMERIC(time)) return;
        int64_t pts = CMTimeConvertScale(time, Rate, kCMTimeRoundingMethod_Default).value;
        if (pts < 0 || pts > INT64_MAX / 2) return;
        if (pts < _resume) return;
        int i = type == SCStreamOutputTypeAudio ? Remote : Mic;
        AVAudioPCMBuffer *pcm = [self convert:sample index:i];
        if (pcm) [self append:pcm index:i start:pts - _shift];
    }
}

// Move to the current default microphone when the chosen one is unplugged.
- (void)replaceMicrophone:(double)now {
    if (_mic.connected || !_stream || now < _replug) return;
    _replug = now + 2;
    AVCaptureDevice *next = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeAudio];
    if (!next.connected || !next.uniqueID.length) return;
    _config.microphoneCaptureDeviceID = next.uniqueID;
    [_stream updateConfiguration:_config completionHandler:^(NSError *error) {
        dispatch_async(captureQueue(), ^{ if (!error && active == self) self->_mic = next; });
    }];
}

// Bit 0: no microphone packets for three seconds. Bit 1: no application audio.
- (int)missing {
    if (_paused) return 0;
    double limit = NSProcessInfo.processInfo.systemUptime - 3;
    return (_track[Mic].heard < limit) | (_track[Remote].heard < limit) << 1;
}

- (int)read:(unsigned char *)mic remote:(unsigned char *)remote frames:(size_t)count {
    double now = NSProcessInfo.processInfo.systemUptime;
    if (_app.terminated || (!_paused && now > _deadline)) {
        [self shutdown];
        return -1;
    }
    [self replaceMicrophone:now];
    if (_paused || _cursor < 0) return 0;
    size_t ready = (size_t)(MIN(_track[Mic].end, _track[Remote].end) - _cursor);
    size_t frames = MIN(count, ready);
    if (frames) _deadline = now + 15;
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

int tape_capture_missing(void) {
    __block int mask = 0;
    dispatch_sync(captureQueue(), ^{ mask = [active missing]; });
    return mask;
}

void tape_capture_pause(bool pause) {
    dispatch_sync(captureQueue(), ^{ [active pause:pause]; });
}

void tape_capture_stop(void) {
    dispatch_sync(captureQueue(), ^{ [active shutdown]; });
}
