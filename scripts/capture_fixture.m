// Compile this synthetic test alone. Never request capture permissions.
#import "../native/capture.m"
#include <assert.h>

@interface Synthetic : TapeCapture
- (void)verify;
@end

@implementation Synthetic
- (void)verify {
    _cursor = -1;
    for (int step=0; step<100; step++) {
        for (int track=0; track<2; track++) {
            double rate = track ? 44100 : 48000;
            int frames = rate / 100;
            AudioStreamBasicDescription fmt = {
                .mSampleRate = rate, .mFormatID = kAudioFormatLinearPCM,
                .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                .mBytesPerFrame = 4, .mBytesPerPacket = 4, .mFramesPerPacket = 1,
                .mBitsPerChannel = 32, .mChannelsPerFrame = 1
            };
            CMAudioFormatDescriptionRef desc;
            assert(!CMAudioFormatDescriptionCreate(NULL, &fmt, 0, NULL, 0, NULL, NULL, &desc));
            float tones[480];
            for (int i=0; i<frames; ++i)
                tones[i] = 0.3*sin(2*M_PI*(track? 880 : 440)*i / rate);
            CMBlockBufferRef block;
            assert(!CMBlockBufferCreateWithMemoryBlock(NULL, tones, frames*4, kCFAllocatorNull, NULL, 0, frames*4, 0, &block));
            CMSampleBufferRef sample;
            assert(!CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, block, desc, frames, CMTimeMake(step, 100), NULL, &sample));
            AVAudioPCMBuffer *pcm = [self convert:sample index:track];
            assert(pcm && pcm.frameLength > 0);
            assert([self append:pcm index:track start:step * 160]);
            CFRelease(sample);
            CFRelease(block);
            CFRelease(desc);
        }
    }
    printf("1s: mic=%lld frames remote=%lld frames\n",_track[Mic].end,_track[Remote].end);
    assert(_track[Mic].end == 16000);
    assert(_track[Remote].end == 16000);
    assert(memcmp(_track[Mic].samples,_track[Remote].samples,32000));
    [self pause:YES];
    assert(!_track[Mic].seen && !_track[Remote].seen && _cursor == -1);
}
@end

int main(void) {
    @autoreleasepool {
        [[Synthetic new] verify];
    }
    return 0;
}
