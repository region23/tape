// Two tracks of one call: the application through a Core Audio process tap, the
// microphone through AVCaptureSession. Blood owns consent, session state and files.
// Track state uses the capture queue. Devices are opened, changed and closed only
// on the hal queue: Core Audio waits for running callbacks while closing them.
#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#include "processes.h"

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
    dispatch_once(&once, ^{ queue = dispatch_queue_create("local.tape.capture", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

static dispatch_queue_t halQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("local.tape.hal", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

static double uptime(void) { return NSProcessInfo.processInfo.systemUptime; }

typedef void (^Packet)(const AudioBufferList *data, AVAudioFormat *format, uint64_t host);

// Sound of the given processes, whatever device they play on. Without the user's
// permission macOS reports no error and delivers zeros.
@interface Tap : NSObject {
    AudioObjectID _tap, _device;
    AudioDeviceIOProcID _proc;
}
- (BOOL)open:(NSArray<NSNumber *> *)processes packet:(Packet)packet;
- (BOOL)follow:(NSArray<NSNumber *> *)processes;
- (void)close;
@end

@implementation Tap
- (BOOL)open:(NSArray<NSNumber *> *)processes packet:(Packet)packet {
    CATapDescription *what = [[CATapDescription alloc] initMonoMixdownOfProcesses:processes];
    what.name = @"Tape";
    what.privateTap = YES;
    what.muteBehavior = CATapUnmuted;
    if (AudioHardwareCreateProcessTap(what,&_tap) != noErr) { _tap = 0; return NO; }
    AudioStreamBasicDescription asbd = {0};
    UInt32 size = sizeof asbd;
    AudioObjectPropertyAddress addr = at(kAudioTapPropertyFormat,kAudioObjectPropertyScopeGlobal);
    NSDictionary *device = @{
        @kAudioAggregateDeviceNameKey: @"Tape", @kAudioAggregateDeviceUIDKey: NSUUID.UUID.UUIDString,
        @kAudioAggregateDeviceIsPrivateKey: @YES, @kAudioAggregateDeviceIsStackedKey: @NO,
        @kAudioAggregateDeviceTapAutoStartKey: @YES, @kAudioAggregateDeviceSubDeviceListKey: @[],
        @kAudioAggregateDeviceTapListKey: @[@{@kAudioSubTapUIDKey: what.UUID.UUIDString, @kAudioSubTapDriftCompensationKey: @YES}],
    };
    AVAudioFormat *format = AudioObjectGetPropertyData(_tap,&addr,0,NULL,&size,&asbd) == noErr
        ? [[AVAudioFormat alloc] initWithStreamDescription:&asbd] : nil;
    if (!format || AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)device,&_device) != noErr
        || AudioDeviceCreateIOProcIDWithBlock(&_proc,_device,captureQueue(),
            ^(const AudioTimeStamp *now, const AudioBufferList *data, const AudioTimeStamp *time, AudioBufferList *out, const AudioTimeStamp *outTime) {
                (void)now; (void)out; (void)outTime;
                if (time->mFlags & kAudioTimeStampHostTimeValid) packet(data,format,time->mHostTime);
            }) != noErr
        || AudioDeviceStart(_device,_proc) != noErr) {
        [self close];
        return NO;
    }
    return YES;
}
- (BOOL)follow:(NSArray<NSNumber *> *)processes {
    AudioObjectPropertyAddress addr = at(kAudioTapPropertyDescription,kAudioObjectPropertyScopeGlobal);
    CFTypeRef value = NULL;
    UInt32 size = sizeof value;
    if (AudioObjectGetPropertyData(_tap,&addr,0,NULL,&size,&value) != noErr || !value) return NO;
    CATapDescription *what = CFBridgingRelease(value);
    what.processes = processes;
    value = (__bridge CFTypeRef)what;
    return AudioObjectSetPropertyData(_tap,&addr,0,NULL,sizeof value,&value) == noErr;
}
- (void)close {
    if (_proc) { AudioDeviceStop(_device,_proc); AudioDeviceDestroyIOProcID(_device,_proc); }
    if (_device) AudioHardwareDestroyAggregateDevice(_device);
    if (_tap) AudioHardwareDestroyProcessTap(_tap);
    _proc = NULL;
    _device = _tap = 0;
}
@end

// Tape's own quiet tone, heard through its own tap. macOS has no public way to
// read this permission, so only the tone proves it. The first tap raises the prompt.
bool tape_hears_itself(void) {
    __block double phase = 0;
    AVAudioEngine *engine = [AVAudioEngine new];
    AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:1];
    AVAudioSourceNode *tone = [[AVAudioSourceNode alloc] initWithFormat:format
        renderBlock:^OSStatus(BOOL *silent, const AudioTimeStamp *time, AVAudioFrameCount n, AudioBufferList *out) {
            (void)silent; (void)time;
            for (AVAudioFrameCount i=0; i<n; i++, phase += 440./48000)
                ((float *)out->mBuffers[0].mData)[i] = .05f * (float)sin(2*M_PI*phase);
            return noErr;
        }];
    [engine attachNode:tone];
    [engine connect:tone to:engine.mainMixerNode format:format];
    __block bool heard = false;
    // The user may still be reading the prompt during the first attempts.
    for (int attempt=0; attempt<5 && !heard; attempt++) {
        if (attempt) [NSThread sleepForTimeInterval:3];
        if (![engine startAndReturnError:nil]) return false;
        NSMutableArray *own = [NSMutableArray new];
        for (NSNumber *process in audio_processes())
            if ((pid_t)property(process.unsignedIntValue,kAudioProcessPropertyPID) == getpid()) [own addObject:process];
        Tap *tap = [Tap new];
        if (own.count && [tap open:own packet:^(const AudioBufferList *data, AVAudioFormat *fmt, uint64_t host) {
            (void)host;
            if (fmt.commonFormat != AVAudioPCMFormatFloat32) return;
            const float *x = data->mBuffers[0].mData;
            for (UInt32 i=0; x && i<data->mBuffers[0].mDataByteSize/sizeof *x; i++) if (fabsf(x[i]) > .001f) heard = true;
        }]) [NSThread sleepForTimeInterval:.8];
        [tap close];
        [engine stop];
    }
    return heard;
}

static BOOL authorized(void) {
    return [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio] == AVAuthorizationStatusAuthorized;
}

// The microphone the call itself uses. Without an answer from the application,
// e.g. while it is muted, stay on the current one if the call has chosen it.
static NSString *choose(NSArray<NSString *> *used, NSString *standard, NSString *current, BOOL followed) {
    if (used.count) return standard && [used containsObject:standard] ? standard
        : current && [used containsObject:current] ? current : used.firstObject;
    return followed && current ? current : standard;
}

static NSArray<NSString *> *microphones(NSArray<NSNumber *> *processes) {
    NSMutableArray *list = [NSMutableArray new];
    for (NSNumber *process in processes) {
        AudioObjectID id = process.unsignedIntValue;
        if (!(audio_use(id) & Input)) continue;
        // A process may list its loudspeakers here too.
        for (NSNumber *device in objects(id,kAudioProcessPropertyDevices,kAudioObjectPropertyScopeInput)) {
            // Echo cancellation wraps the microphone in an aggregate device.
            NSArray *parts = objects(device.unsignedIntValue,kAudioAggregateDevicePropertyActiveSubDeviceList,kAudioObjectPropertyScopeGlobal);
            for (NSNumber *part in parts.count ? parts : @[device]) {
                NSString *uid = text(part.unsignedIntValue,kAudioDevicePropertyDeviceUID);
                if (objects(part.unsignedIntValue,kAudioDevicePropertyStreams,kAudioObjectPropertyScopeInput).count
                    && [AVCaptureDevice deviceWithUniqueID:uid].connected && ![list containsObject:uid]) [list addObject:uid];
            }
        }
    }
    return list;
}

@interface TapeCapture : NSObject <AVCaptureAudioDataOutputSampleBufferDelegate> {
    // Only on the hal queue.
    Tap *_tap;
    NSArray<NSNumber *> *_tapped;
    AVCaptureSession *_session;
    AVCaptureDeviceInput *_input;
    NSMutableDictionary *_owners;
    double _opened;
    BOOL _followed;
    // Only on the capture queue.
    NSString *_bundle;
    AVAudioConverter *_converter[2];
    Track _track[2];
    int64_t _cursor, _resume, _shift;
    double _deadline, _checked, _began; // First sound use by the application.
    BOOL _paused, _playing, _heard, _closed;
}
- (void)prepare:(NSString *)bundle;
- (void)shutdown;
- (void)pause:(BOOL)pause;
- (int)read:(unsigned char *)mic remote:(unsigned char *)remote frames:(size_t)count;
- (int)missing;
@end

static TapeCapture *active;

static int64_t frames(CMTime time) {
    return CMTimeConvertScale(time, Rate, kCMTimeRoundingMethod_Default).value;
}

@implementation TapeCapture

- (void)shutdown {
    if (active != self) return;
    active = nil;
    dispatch_async(halQueue(), ^{
        [self->_tap close];
        [self->_session stopRunning];
        self->_tap = nil;
        self->_session = nil;
    });
}

- (void)prepare:(NSString *)bundle {
    _bundle = bundle;
    _cursor = -1;
    _deadline = uptime() + 15;
    _track[Mic].heard = _track[Remote].heard = uptime();
}

// Follow the call: its processes come and go, and it may change the microphone.
- (void)follow {
    NSString *bundle = _bundle;
    double heard = _track[Remote].heard;
    dispatch_async(halQueue(), ^{
        @autoreleasepool {
            if (!self->_owners) self->_owners = [NSMutableDictionary new];
            NSArray<NSNumber *> *processes = processes_of(bundle, self->_owners);
            [self followMicrophone:processes];
            BOOL playing = NO;
            for (NSNumber *process in processes) if (audio_use(process.unsignedIntValue) & Output) playing = YES;
            [self followSound:processes playing:playing heard:heard];
            BOOL closed = ![NSRunningApplication runningApplicationsWithBundleIdentifier:bundle].count;
            dispatch_async(captureQueue(), ^{
                if (playing && !self->_playing) self->_track[Remote].heard = uptime();
                if (playing && !self->_began) self->_began = uptime();
                self->_playing = playing;
                self->_closed = closed;
            });
        }
    });
}

// Open the tap when the application first plays something: a tap on silent
// processes has nothing to wait for. Reopen it if packets stop while sound goes on.
- (void)followSound:(NSArray<NSNumber *> *)processes playing:(BOOL)playing heard:(double)heard {
    if (_tap && playing && MAX(heard, _opened) < uptime() - 5) { [_tap close]; _tap = nil; }
    if (_tap && ![processes isEqual:_tapped] && processes.count) {
        if ([_tap follow:processes]) _tapped = processes;
        else { [_tap close]; _tap = nil; }
    }
    if (_tap || !playing) return;
    __weak TapeCapture *weak = self;
    Tap *tap = [Tap new];
    if (![tap open:processes packet:^(const AudioBufferList *data, AVAudioFormat *format, uint64_t host) {
        [weak sound:data format:format time:CMClockMakeHostTimeFromSystemUnits(host)];
    }]) return;
    _tap = tap;
    _tapped = processes;
    _opened = uptime();
}

- (void)followMicrophone:(NSArray<NSNumber *> *)processes {
    NSArray<NSString *> *used = microphones(processes);
    AVCaptureDevice *current = _input.device;
    NSString *wanted = choose(used, [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeAudio].uniqueID,
        current.connected ? current.uniqueID : nil, _followed);
    if (used.count) _followed = YES;
    if (!_session) {
        AVCaptureAudioDataOutput *output = [AVCaptureAudioDataOutput new];
        [output setSampleBufferDelegate:self queue:captureQueue()];
        _session = [AVCaptureSession new];
        [_session addOutput:output];
    }
    if (wanted && ![wanted isEqualToString:current.uniqueID]) {
        AVCaptureDevice *device = [AVCaptureDevice deviceWithUniqueID:wanted];
        AVCaptureDeviceInput *next = device ? [AVCaptureDeviceInput deviceInputWithDevice:device error:nil] : nil;
        if (next) {
            [_session beginConfiguration];
            if (_input) [_session removeInput:_input];
            if ([_session canAddInput:next]) { [_session addInput:next]; _input = next; }
            else if (_input) [_session addInput:_input];
            [_session commitConfiguration];
        }
    }
    if (_input && !_session.running) [_session startRunning];
}

- (void)pause:(BOOL)pause {
    if (_paused == pause) return;
    _paused = pause;
    _cursor = -1;
    _shift = 0;
    memset(_track, 0, sizeof _track);
    _track[Mic].heard = _track[Remote].heard = uptime();
    _converter[Mic] = _converter[Remote] = nil;
    if (!pause) {
        // Exclude packets recorded before the pause ended.
        _resume = frames(CMClockGetTime(CMClockGetHostTimeClock())) + 1;
        _deadline = uptime() + 15;
    }
}

// Both sources use their own hardware format. copy fills one part of the packet.
- (AVAudioPCMBuffer *)convert:(AVAudioFormat *)format frames:(int64_t)n index:(int)index
    copy:(BOOL (^)(int64_t at, AVAudioFrameCount part, AudioBufferList *to))copy {
    const AudioStreamBasicDescription *asbd = format.streamDescription;
    if (!asbd || asbd->mFormatID != kAudioFormatLinearPCM || !isfinite(asbd->mSampleRate)
        || asbd->mSampleRate < 8000 || asbd->mSampleRate > 192000 || n < 1 || n > asbd->mSampleRate) return nil;
    AVAudioConverter *converter = _converter[index];
    // A headset can change its format in the middle of a call.
    if (!converter || ![converter.inputFormat isEqual:format]) {
        AVAudioFormat *dest = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatInt16
            sampleRate:Rate channels:1 interleaved:YES];
        converter = [[AVAudioConverter alloc] initFromFormat:format toFormat:dest];
        if (!converter) return nil;
        converter.primeMethod = AVAudioConverterPrimeMethod_None;
        // Interfaces with many inputs carry the microphone on the first one.
        if (asbd->mChannelsPerFrame > 2) converter.channelMap = @[@0];
        _converter[index] = converter;
    }
    AVAudioFrameCount capacity = (AVAudioFrameCount)ceil(n * Rate / asbd->mSampleRate) + 128;
    AVAudioPCMBuffer *out = [[AVAudioPCMBuffer alloc] initWithPCMFormat:converter.outputFormat frameCapacity:capacity];
    if (!out) return nil;
    __block int64_t done = 0;
    AVAudioConverterOutputStatus status = [converter convertToBuffer:out error:nil
        withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount wanted, AVAudioConverterInputStatus *state) {
        // The converter ignores anything beyond the requested count, usually 4096.
        AVAudioFrameCount part = (AVAudioFrameCount)MIN(n - done, (int64_t)MAX(wanted, 1));
        AVAudioPCMBuffer *input = part ? [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:part] : nil;
        input.frameLength = part;
        if (!input || !copy(done, part, input.mutableAudioBufferList)) {
            *state = AVAudioConverterInputStatus_NoDataNow;
            return nil;
        }
        done += part;
        *state = AVAudioConverterInputStatus_HaveData;
        return input;
    }];
    return status == AVAudioConverterOutputStatus_Error ? nil : out;
}

- (AVAudioPCMBuffer *)convert:(CMSampleBufferRef)sample index:(int)index {
    CMAudioFormatDescriptionRef desc = CMSampleBufferGetFormatDescription(sample);
    const AudioStreamBasicDescription *asbd = desc ? CMAudioFormatDescriptionGetStreamBasicDescription(desc) : NULL;
    if (!asbd || !asbd->mChannelsPerFrame || asbd->mChannelsPerFrame > 64) return nil;
    AVAudioChannelLayout *layout = asbd->mChannelsPerFrame > 2 ? [AVAudioChannelLayout
        layoutWithLayoutTag:kAudioChannelLayoutTag_DiscreteInOrder | asbd->mChannelsPerFrame] : nil;
    return [self convert:[[AVAudioFormat alloc] initWithStreamDescription:asbd channelLayout:layout]
        frames:CMSampleBufferGetNumSamples(sample) index:index copy:^BOOL(int64_t at, AVAudioFrameCount part, AudioBufferList *to) {
            return CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, (int32_t)at, (int32_t)part, to) == noErr;
        }];
}

- (AVAudioPCMBuffer *)convertSound:(const AudioBufferList *)data format:(AVAudioFormat *)format {
    UInt32 width = format.streamDescription->mBytesPerFrame;
    if (!width || !data->mNumberBuffers || !data->mBuffers[0].mData) return nil;
    return [self convert:format frames:data->mBuffers[0].mDataByteSize / width index:Remote
        copy:^BOOL(int64_t at, AVAudioFrameCount part, AudioBufferList *to) {
            if (to->mNumberBuffers != data->mNumberBuffers) return NO;
            for (UInt32 i=0; i<to->mNumberBuffers; i++) {
                if ((at + part) * width > data->mBuffers[i].mDataByteSize) return NO;
                memcpy(to->mBuffers[i].mData, (const char *)data->mBuffers[i].mData + at * width, part * width);
            }
            return YES;
        }];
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
    track->heard = uptime();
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
    // An application that plays nothing sends nothing. Do not wait for it.
    silence(other, track->end - (index == Mic && !_playing ? Rate/2 : Lag));
}

- (void)add:(AVAudioPCMBuffer *)pcm index:(int)index time:(CMTime)time {
    int64_t pts = CMTIME_IS_NUMERIC(time) ? frames(time) : -1;
    if (pcm && pts >= _resume && pts >= 0 && pts < INT64_MAX / 2) [self append:pcm index:index start:pts - _shift];
}

- (void)sound:(const AudioBufferList *)data format:(AVAudioFormat *)format time:(CMTime)time {
    if (active != self || _paused) return;
    @autoreleasepool {
        AVAudioPCMBuffer *pcm = [self convertSound:data format:format];
        for (AVAudioFrameCount i=0; i<pcm.frameLength && !_heard; i++) _heard = pcm.int16ChannelData[0][i] != 0;
        [self add:pcm index:Remote time:time];
    }
}

- (void)captureOutput:(AVCaptureOutput *)output didOutputSampleBuffer:(CMSampleBufferRef)sample fromConnection:(AVCaptureConnection *)connection {
    (void)output; (void)connection;
    if (active != self || _paused || !CMSampleBufferDataIsReady(sample)) return;
    @autoreleasepool {
        CMTime time = CMSampleBufferGetPresentationTimeStamp(sample);
        CMClockRef clock = _session.synchronizationClock;
        // The tap uses the host clock. Put the microphone on the same one.
        if (clock) time = CMSyncConvertTime(time, clock, CMClockGetHostTimeClock());
        [self add:[self convert:sample index:Mic] index:Mic time:time];
    }
}

// Bit 0: no microphone packets for three seconds. Bit 1: the application plays,
// but its sound does not arrive. A silent application is not a fault. Bit 2: a
// minute of pure zeros, which is also what macOS sends without its permission.
- (int)missing {
    if (_paused) return 0;
    double limit = uptime() - 3;
    return (_track[Mic].heard < limit) | (_playing && _track[Remote].heard < limit) << 1
        | (_playing && !_heard && _began < limit - 57) << 2;
}

- (int)read:(unsigned char *)mic remote:(unsigned char *)remote frames:(size_t)count {
    double now = uptime();
    if (_closed || (!_paused && now > _deadline)) {
        [self shutdown];
        return _closed ? -2 : -1;
    }
    if (now >= _checked + 1) { _checked = now; [self follow]; }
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
        if (![NSRunningApplication runningApplicationsWithBundleIdentifier:identifier].count
            || [identifier isEqualToString:NSBundle.mainBundle.bundleIdentifier]) return 0;
        __block int started = 0;
        dispatch_sync(captureQueue(), ^{
            if (active) return;
            active = [TapeCapture new];
            [active prepare:identifier];
            started = 1;
        });
        return started;
    }
}

// Frames, -1 after a failure, -2 when the application was closed.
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
