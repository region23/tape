// Exercise the real WASAPI packet queue in isolation. No COM initialization,
// permissions, device opening, playback or file I/O.
#include "../audio.c"
#include <assert.h>

typedef struct {
    IAudioCaptureClient client;
    int16_t samples[160];
    UINT64 stamp;
    DWORD flags;
    bool released;
} Packet;

static HRESULT STDMETHODCALLTYPE get(IAudioCaptureClient *c,BYTE **p,UINT32 *n,DWORD *flags,
                                     UINT64 *position,UINT64 *stamp) {
    (void)position;
    Packet *b=(Packet *)c;
    if (b->released) return AUDCLNT_S_BUFFER_EMPTY;
    *p=(BYTE *)b->samples;
    *n=ARRAYSIZE(b->samples); *flags=b->flags; *stamp=b->stamp;
    return S_OK;
}
static HRESULT STDMETHODCALLTYPE done(IAudioCaptureClient *c,UINT32 n) {
    Packet *b=(Packet *)c;
    assert(n==ARRAYSIZE(b->samples) && !b->released);
    b->released=true;
    return S_OK;
}
static bool feed(int channel,int16_t sample,int offset,DWORD flags) {
    static IAudioCaptureClientVtbl vtable={.GetBuffer=get,.ReleaseBuffer=done};
    Track *t=&active->tracks[channel];
    Packet b={.client={&vtable},.stamp=active->origin+offset*TICKS_PER_FRAME,.flags=flags};
    for (unsigned i=0; i<ARRAYSIZE(b.samples); ++i) b.samples[i]=sample;
    t->input=&b.client;
    bool ok=packet(active,t);
    t->input=NULL;
    assert(b.released);
    return ok;
}
int main(void) {
    static Recorder r;
    active=&r; r.origin=now();
    unsigned char mic[320],remote[320];
    for (int i=0; i<420; ++i) {
        assert(feed(0,11,i*160,0));
        assert(tape_capture_read(mic,sizeof(mic),remote,sizeof(remote))==0);
        assert(feed(1,23,i*160,i==1 ? AUDCLNT_BUFFERFLAGS_SILENT : 0));
        assert(tape_capture_read(mic,sizeof(mic),remote,sizeof(remote))==160);
        assert(mic[0]==11 && remote[0]==(i==1 ? 0 : 23));
    }
    tape_capture_pause(true);
    assert(feed(0,14,0,0) && feed(1,33,0,0));
    assert(!tape_capture_read(mic,sizeof(mic),remote,sizeof(remote)));
    tape_capture_pause(false);
    assert(feed(0,14,-10,0) && feed(1,33,-10,0));
    assert(!tape_capture_read(mic,sizeof(mic),remote,sizeof(remote)));
    assert(feed(0,2,0,0) && feed(1,3,40,0));
    assert(tape_capture_read(mic,sizeof(mic),remote,sizeof(remote))==160);
    assert(mic[0]==2 && !remote[0] && remote[80]==3);
    assert(!feed(0,1,FRAMES+160,0));
    return 0;
}
