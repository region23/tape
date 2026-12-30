// Compile this synthetic test alone. Never request capture permissions.
#import "../native/capture.m"
#include <assert.h>

@interface Synthetic : TapeCapture
@end

@implementation Synthetic
- (void)reset {
    memset(_track, 0, sizeof _track);
    _converter[Mic] = _converter[Remote] = nil;
    _cursor = -1;
    _shift = 0;
}

// One packet of a 440 Hz tone, stamped like the OS stamps it.
- (void)feed:(int)track rate:(double)rate channels:(int)channels at:(int64_t)first frames:(int)n {
    AudioStreamBasicDescription fmt = {
        .mSampleRate = rate, .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        .mBytesPerFrame = 4*channels, .mBytesPerPacket = 4*channels, .mFramesPerPacket = 1,
        .mBitsPerChannel = 32, .mChannelsPerFrame = channels
    };
    CMAudioFormatDescriptionRef desc;
    assert(!CMAudioFormatDescriptionCreate(NULL, &fmt, 0, NULL, 0, NULL, NULL, &desc));
    float *tone = calloc(n*channels, 4);
    for (int i=0; i<n; i++) tone[i*channels] = 0.3*sin(2*M_PI*440*(first+i)/rate);
    CMBlockBufferRef block;
    assert(!CMBlockBufferCreateWithMemoryBlock(NULL, tone, n*4*channels, kCFAllocatorNull, NULL, 0, n*4*channels, 0, &block));
    CMSampleBufferRef sample;
    CMTime time = CMTimeMake(first, rate);
    assert(!CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, block, desc, n, time, NULL, &sample));
    AVAudioPCMBuffer *pcm = [self convert:sample index:track];
    assert(pcm);
    [self append:pcm index:track start:CMTimeConvertScale(time, Rate, kCMTimeRoundingMethod_Default).value - _shift];
    CFRelease(sample); CFRelease(block); CFRelease(desc); free(tone);
}
- (void)feed:(int)track rate:(double)rate from:(double)a to:(double)b size:(int)n {
    for (int64_t at=a*rate; at+n<=b*rate; at+=n) [self feed:track rate:rate channels:1 at:at frames:n];
}
// Residual after removing the best 440 Hz sine. A click or a lost sample shows up here.
- (double)snr:(int)track from:(double)a to:(double)b {
    double sc=0, ss=0, total=0; int n=(b-a)*Rate;
    n -= n % 400; // Whole periods.
    const int16_t *x=_track[track].samples+(int)(a*Rate);
    for (int i=0; i<n; i++) { sc+=x[i]*cos(2*M_PI*440*i/Rate); ss+=x[i]*sin(2*M_PI*440*i/Rate); total+=(double)x[i]*x[i]; }
    double tone=2*(sc*sc+ss*ss)/n;
    return 10*log10(tone/MAX(1e-9,total-tone));
}
- (int)zeros:(int)track from:(double)a to:(double)b {
    int n=0;
    for (int i=a*Rate; i<(int)(b*Rate); i++) n += !_track[track].samples[i];
    return n;
}

- (void)verify {
    int sizes[][2] = {{48000,480},{48000,512},{48000,1024},{48000,4800},{48000,9600},{44100,441},{44100,512},{24000,512},{16000,512},{16000,171}};
    for (size_t i=0; i<sizeof sizes/sizeof *sizes; i++) {
        [self reset];
        [self feed:Mic rate:sizes[i][0] from:0 to:3 size:sizes[i][1]];
        double db=[self snr:Mic from:.5 to:2.5];
        printf("%d Hz / %d: %.1f dB, %lld frames\n", sizes[i][0], sizes[i][1], db, _track[Mic].end);
        assert(db > 60 && llabs(_track[Mic].end-3*Rate) < 700);
    }

    // The microphone joins 1.4 s late. Then 0.6 s are lost. Neither stops capture.
    [self reset];
    for (int i=0; i<500; i++) {
        double t=i/100.;
        [self feed:Remote rate:48000 channels:1 at:i*480 frames:480];
        if (t>=1.4 && (t<3 || t>=3.6)) [self feed:Mic rate:48000 channels:1 at:i*480 frames:480];
    }
    assert(_cursor==0 && llabs(_track[Mic].end-5*Rate)<=Jitter && llabs(_track[Remote].end-5*Rate)<=Jitter);
    assert([self zeros:Mic from:0 to:1.39]==(int)(1.39*Rate) && [self zeros:Mic from:3.01 to:3.59]>=(int)(.58*Rate)-2);
    assert([self snr:Mic from:1.5 to:2.9]>60 && [self snr:Mic from:3.7 to:4.9]>60);

    // A silent device is padded. The live track stays readable, on the same timeline.
    [self reset];
    [self feed:Remote rate:48000 from:0 to:10 size:512];
    assert(_track[Remote].end-_track[Mic].end==Lag);

    // An hour passes, e.g. sleep, after the reader has drained the buffer.
    [self reset];
    for (int part=0; part<2; part++) {
        double base=part*3600;
        for (int i=0; i<100; i++) for (int t=0; t<2; t++)
            [self feed:t rate:48000 channels:1 at:(int64_t)(base*48000)+i*480 frames:480];
        _cursor=MIN(_track[Mic].end,_track[Remote].end);
    }
    assert(llabs(_track[Mic].end-2*Rate)<=2*Jitter && llabs(_track[Remote].end-_track[Mic].end)<=2*Jitter);

    // Drift of 100 ppm between the device and the clock never tears the sound.
    [self reset];
    for (int i=0; i<1200; i++) {
        AVAudioPCMBuffer *pcm=[[AVAudioPCMBuffer alloc] initWithPCMFormat:[[AVAudioFormat alloc]
            initWithCommonFormat:AVAudioPCMFormatInt16 sampleRate:Rate channels:1 interleaved:YES] frameCapacity:320];
        pcm.frameLength=320;
        for (int k=0; k<320; k++) pcm.int16ChannelData[0][k]=1;
        [self append:pcm index:Mic start:llround(i*320*1.0001)];
    }
    assert(llabs(_track[Mic].end-llround(1200*320*1.0001))<=Jitter+1 && ![self zeros:Mic from:0 to:23]);

    // Nothing plays in the application. The microphone must not wait three seconds.
    [self reset];
    [self feed:Mic rate:48000 from:0 to:2 size:512];
    assert(_track[Mic].end-_track[Remote].end==Rate/2);
    _playing = YES;
    [self reset];
    [self feed:Mic rate:48000 from:0 to:4 size:512];
    assert(_track[Mic].end-_track[Remote].end==Lag);

    // Tap packets: plain and split channels, on the clock of the microphone.
    for (int split=0; split<2; split++) {
        [self reset];
        active = self;
        AVAudioFormat *fmt = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:48000 channels:split+1 interleaved:NO];
        for (int64_t at=0; at<3*48000; at+=512) {
            AVAudioPCMBuffer *in = [[AVAudioPCMBuffer alloc] initWithPCMFormat:fmt frameCapacity:512];
            in.frameLength = 512;
            for (int c=0; c<=split; c++) for (int i=0; i<512; i++) in.floatChannelData[c][i] = .3f*(float)sin(2*M_PI*440*(at+i)/48000);
            [self sound:in.audioBufferList format:fmt time:CMTimeMake(at,48000)];
        }
        double db = [self snr:Remote from:.5 to:2.5];
        printf("tap, %d channel(s): %.1f dB, %lld frames\n", split+1, db, _track[Remote].end);
        assert(db > 60 && llabs(_track[Remote].end-3*Rate) < 700 && _heard);
        active = nil;
    }

    // The call decides which microphone is recorded.
    assert([choose(@[@"headset"],@"built-in",@"built-in",NO) isEqual:@"headset"]);
    assert([choose(@[@"headset",@"built-in"],@"built-in",@"headset",YES) isEqual:@"built-in"]);
    assert([choose(@[@"a",@"b"],@"c",@"b",YES) isEqual:@"b"]);
    assert([choose(@[],@"built-in",@"headset",YES) isEqual:@"headset"]);  // Muted in the call.
    assert([choose(@[],@"built-in",@"headset",NO) isEqual:@"built-in"]);  // The default has changed.
    assert([choose(@[],@"built-in",nil,YES) isEqual:@"built-in"]);        // Unplugged.
    assert(!choose(@[],nil,nil,NO));

    // Format changes and interfaces with many channels keep going.
    [self reset];
    [self feed:Mic rate:48000 channels:1 at:0 frames:4800];
    [self feed:Mic rate:16000 channels:1 at:1600 frames:1600];
    [self feed:Mic rate:48000 channels:4 at:9600 frames:9600];
    assert(llabs(_track[Mic].end-6400)<=2*Jitter && [self zeros:Mic from:.25 to:.35]<100);

    [self pause:YES];
    assert(!_track[Mic].end && !_track[Remote].end && _cursor == -1 && ![self missing]);
    puts("capture timeline OK");
}
@end

int main(void) {
    @autoreleasepool { [[Synthetic new] verify]; }
    return 0;
}
