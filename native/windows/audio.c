// WASAPI only. Never fall back to a system-wide loopback device.
#include "host.h"
#include <tlhelp32.h>
#include <objbase.h>
#include <initguid.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
#if __has_include(<audioclientactivationparams.h>)
#include <audioclientactivationparams.h>
#endif
#ifndef VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK
// ABI from Windows SDK audioclientactivationparams.h, missing in MinGW.
#define VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK L"VAD\\Process_Loopback"
enum { AUDIOCLIENT_ACTIVATION_TYPE_PROCESS_LOOPBACK=1, PROCESS_LOOPBACK_MODE_INCLUDE_TARGET_PROCESS_TREE=0 };
typedef struct {
    DWORD ActivationType;
    struct { DWORD TargetProcessId, ProcessLoopbackMode; } ProcessLoopbackParams;
} AUDIOCLIENT_ACTIVATION_PARAMS;
#endif

static bool supports_loopback(void) {
    typedef LONG (WINAPI *Version)(OSVERSIONINFOW *);
    Version query=(Version)GetProcAddress(GetModuleHandleW(L"ntdll.dll"),"RtlGetVersion");
    OSVERSIONINFOW v={.dwOSVersionInfoSize=sizeof(v)};
    return query && !query(&v) && v.dwBuildNumber>=20348;
}
static IMMDevice *microphone(void) {
    IMMDeviceEnumerator *list=NULL;
    IMMDevice *dev=NULL;
    if (SUCCEEDED(CoCreateInstance(&CLSID_MMDeviceEnumerator,NULL,CLSCTX_INPROC_SERVER,
        &IID_IMMDeviceEnumerator,(void **)&list))) {
        IMMDeviceEnumerator_GetDefaultAudioEndpoint(list,eCapture,eCommunications,&dev);
        IMMDeviceEnumerator_Release(list);
    }
    return dev;
}
static bool denied(HKEY root,const WCHAR *path) {
    WCHAR value[20];
    DWORD size=sizeof(value);
    return RegGetValueW(root,path,L"Value",RRF_RT_REG_SZ,NULL,value,&size)==ERROR_SUCCESS
        && _wcsicmp(value,L"Allow")!=0;
}
#define MIC_POLICY L"Software\\Microsoft\\Windows\\CurrentVersion\\CapabilityAccessManager\\ConsentStore\\microphone"
int tape_permission(int kind,bool ask) {
    if (kind==2) return supports_loopback() ? 1 : -1;
    if (kind==4 && ask) ShellExecuteW(NULL,L"open",L"ms-settings:notifications",NULL,NULL,SW_SHOWNORMAL);
    if (kind!=1) return 0;
    // Preflight only. No stream is activated until Blood confirms recording.
    IMMDevice *dev=microphone();
    bool present=dev!=NULL;
    if (dev) IMMDevice_Release(dev);
    if (present && !denied(HKEY_LOCAL_MACHINE,MIC_POLICY) && !denied(HKEY_CURRENT_USER,MIC_POLICY)
        && !denied(HKEY_CURRENT_USER,MIC_POLICY L"\\NonPackaged")) return 1;
    if (ask) ShellExecuteW(NULL,L"open",L"ms-settings:privacy-microphone",NULL,NULL,SW_SHOWNORMAL);
    return -1;
}

int tape_permission_view(int kind, bool force) {
    (void)force;
    return tape_permission(kind, false);
}

// Exact executable path in our logon session. Chromium child processes may
// share the same executable. Reject multiple independent roots.
static HANDLE target_process(const WCHAR *path) {
    const WCHAR *name=wcsrchr(path,L'\\');
    DWORD session;
    if (!name || !ProcessIdToSessionId(GetCurrentProcessId(),&session)) return NULL;
    HANDLE list=CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS,0);
    if (list==INVALID_HANDLE_VALUE) return NULL;
    PROCESSENTRY32W e={.dwSize=sizeof(e)};
    struct { DWORD pid,parent; HANDLE process; } found[512];
    int count=0;
    for (BOOL ok=Process32FirstW(list,&e); ok; ok=Process32NextW(list,&e)) {
        DWORD sid;
        if (_wcsicmp(e.szExeFile,name+1) || e.th32ProcessID==GetCurrentProcessId() ||
            !ProcessIdToSessionId(e.th32ProcessID,&sid) || sid!=session) continue;
        HANDLE proc=OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION|SYNCHRONIZE,FALSE,e.th32ProcessID);
        if (!proc) continue;
        WCHAR full[32768];
        DWORD n=ARRAYSIZE(full);
        if (!QueryFullProcessImageNameW(proc,0,full,&n) || _wcsicmp(path,full)) { CloseHandle(proc); continue; }
        found[count].pid=e.th32ProcessID;
        found[count].parent=e.th32ParentProcessID;
        found[count++].process=proc;
        if (count==(int)ARRAYSIZE(found)) break;
    }
    CloseHandle(list);
    int roots=0, root=-1;
    for (int i=0; i<count; i++) {
        bool child=false;
        for (int j=0; j<count; j++) if (found[i].parent==found[j].pid) child=true;
        if (!child) { root=i; ++roots; }
    }
    if (roots!=1 || count==(int)ARRAYSIZE(found)) root=-1;
    for (int i=0; i<count; i++) if (i!=root) CloseHandle(found[i].process);
    return root<0 ? NULL : found[root].process;
}

typedef IActivateAudioInterfaceCompletionHandler Completion;
typedef struct {
    Completion com;
    LONG refs;
    HANDLE ready;
    AUDIOCLIENT_ACTIVATION_PARAMS params;
    PROPVARIANT blob;
} Request;
static ULONG STDMETHODCALLTYPE retain(Completion *c) { return InterlockedIncrement(&((Request *)c)->refs); }
static ULONG STDMETHODCALLTYPE release(Completion *c) {
    Request *r=(Request *)c;
    ULONG refs=InterlockedDecrement(&r->refs);
    if (!refs) { CloseHandle(r->ready); free(r); }
    return refs;
}
static HRESULT STDMETHODCALLTYPE query(Completion *c,REFIID iid,void **result) {
    if (!result) return E_POINTER;
    *result=NULL;
    if (!IsEqualIID(iid,&IID_IUnknown) && !IsEqualIID(iid,&IID_IAgileObject)
        && !IsEqualIID(iid,&IID_IActivateAudioInterfaceCompletionHandler)) return E_NOINTERFACE;
    *result=c; retain(c); return S_OK;
}
static HRESULT STDMETHODCALLTYPE activated(Completion *c,IActivateAudioInterfaceAsyncOperation *op) {
    (void)op;
    SetEvent(((Request *)c)->ready);
    return S_OK;
}
static IAudioClient *loopback(DWORD pid) {
    static IActivateAudioInterfaceCompletionHandlerVtbl methods={query,retain,release,activated};
    Request *r=calloc(1,sizeof(*r));
    if (!r) return NULL;
    r->com.lpVtbl=&methods; r->refs=1;
    r->ready=CreateEventW(NULL,TRUE,FALSE,NULL);
    if (!r->ready) { free(r); return NULL; }
    r->params.ActivationType=AUDIOCLIENT_ACTIVATION_TYPE_PROCESS_LOOPBACK;
    r->params.ProcessLoopbackParams.TargetProcessId=pid;
    r->params.ProcessLoopbackParams.ProcessLoopbackMode=PROCESS_LOOPBACK_MODE_INCLUDE_TARGET_PROCESS_TREE;
    r->blob.vt=VT_BLOB;
    r->blob.blob.cbSize=sizeof(r->params);
    r->blob.blob.pBlobData=(BYTE *)&r->params;
    IActivateAudioInterfaceAsyncOperation *op=NULL;
    IAudioClient *client=NULL;
    HRESULT result=E_FAIL;
    IUnknown *u=NULL;
    if (SUCCEEDED(ActivateAudioInterfaceAsync(VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK,&IID_IAudioClient,
            &r->blob,&r->com,&op)) && WaitForSingleObject(r->ready,5000)==WAIT_OBJECT_0
        && SUCCEEDED(IActivateAudioInterfaceAsyncOperation_GetActivateResult(op,&result,&u))
        && SUCCEEDED(result) && u)
        IUnknown_QueryInterface(u,&IID_IAudioClient,(void **)&client);
    if (u) IUnknown_Release(u);
    if (op) IActivateAudioInterfaceAsyncOperation_Release(op);
    release(&r->com);
    return client;
}

// 4 seconds of mono PCM per track. All IAudio* interfaces stay on the worker.
// Match on WASAPI packet timestamps (100 ns), preserving real silent packets.
enum { FRAMES=64000, TICKS_PER_FRAME=625 };
typedef struct {
    IAudioClient *audio;
    IAudioCaptureClient *input;
    HANDLE ready;
    uint64_t tail;
    int16_t pcm[FRAMES];
} Track;
typedef struct {
    SRWLOCK lock;
    HANDLE target, thread, opened, stop;
    Track tracks[2];
    bool running, paused, failed;
    uint64_t origin, cursor;
} Recorder;
static Recorder *active;
static uint64_t now(void) {
    LARGE_INTEGER ticks, rate;
    QueryPerformanceCounter(&ticks); QueryPerformanceFrequency(&rate);
    return (uint64_t)(ticks.QuadPart*(10000000./rate.QuadPart));
}
static bool initialize(Track *t,bool remote) {
    WAVEFORMATEX pcm={WAVE_FORMAT_PCM,1,16000,32000,2,16,0};
    DWORD flags=AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM|AUDCLNT_STREAMFLAGS_EVENTCALLBACK;
    if (remote) flags|=AUDCLNT_STREAMFLAGS_LOOPBACK;
    t->ready=CreateEventW(NULL,FALSE,FALSE,NULL);
    return t->audio && t->ready && SUCCEEDED(IAudioClient_Initialize(t->audio,AUDCLNT_SHAREMODE_SHARED,
        flags,0,0,&pcm,NULL)) && SUCCEEDED(IAudioClient_GetService(t->audio,&IID_IAudioCaptureClient,(void **)&t->input))
        && SUCCEEDED(IAudioClient_SetEventHandle(t->audio,t->ready));
}
static bool packet(Recorder *r,Track *t) {
    for (;;) {
        BYTE *data=NULL;
        UINT32 frames=0;
        DWORD flags=0;
        UINT64 stamp=0;
        HRESULT hr=IAudioCaptureClient_GetBuffer(t->input,&data,&frames,&flags,NULL,&stamp);
        if (hr==AUDCLNT_S_BUFFER_EMPTY) return true;
        if (FAILED(hr)) return false;
        const UINT32 acquired=frames;
        AcquireSRWLockExclusive(&r->lock);
        bool ok=true;
        if (!r->paused && frames) {
            uint64_t pos=t->tail;
            if (!(flags&AUDCLNT_BUFFERFLAGS_TIMESTAMP_ERROR) && stamp) {
                if (stamp<r->origin) frames=0; // discard packets straddling a resume
                else pos=(stamp-r->origin)/TICKS_PER_FRAME;
            }
            // Small timestamp jitter must not drop samples or create gaps.
            if (t->tail && pos<t->tail+32 && pos+32>t->tail) pos=t->tail;
            if (pos+frames>r->cursor+FRAMES) ok=false;
            if (ok && frames) {
                while (t->tail<pos) { t->pcm[t->tail%FRAMES]=0; ++t->tail; }
                for (uint32_t i=0; i<frames; ++i) {
                    if (pos+i<t->tail) continue;
                    t->pcm[t->tail++%FRAMES]=(flags&AUDCLNT_BUFFERFLAGS_SILENT) || !data ? 0 : ((int16_t *)data)[i];
                }
            }
        }
        ReleaseSRWLockExclusive(&r->lock);
        if (FAILED(IAudioCaptureClient_ReleaseBuffer(t->input,acquired)) || !ok) return false;
    }
}
static DWORD WINAPI capture(void *arg) {
    Recorder *r=arg;
    Track *mic=&r->tracks[0], *app=&r->tracks[1];
    bool com=SUCCEEDED(CoInitializeEx(NULL,COINIT_MULTITHREADED));
    IMMDevice *dev=com ? microphone() : NULL;
    if (dev) {
        IMMDevice_Activate(dev,&IID_IAudioClient,CLSCTX_ALL,NULL,(void **)&mic->audio);
        IMMDevice_Release(dev);
        app->audio=loopback(GetProcessId(r->target));
    }
    bool ok=initialize(app,true) && initialize(mic,false) && WaitForSingleObject(r->target,0)==WAIT_TIMEOUT;
    r->origin=now();
    if (ok) ok=SUCCEEDED(IAudioClient_Start(app->audio)) && SUCCEEDED(IAudioClient_Start(mic->audio));
    r->running=ok;
    SetEvent(r->opened);
    HANDLE handles[]={r->stop,r->target,mic->ready,app->ready};
    while (ok) {
        DWORD event=WaitForMultipleObjects(ARRAYSIZE(handles),handles,FALSE,3000);
        if (event==WAIT_OBJECT_0) break;
        ok=(event==WAIT_OBJECT_0+2 || event==WAIT_OBJECT_0+3) && packet(r,&r->tracks[event-WAIT_OBJECT_0-2]);
    }
    AcquireSRWLockExclusive(&r->lock);
    r->failed=!ok;
    ReleaseSRWLockExclusive(&r->lock);
    for (int i=0; i<2; ++i) {
        Track *t=&r->tracks[i];
        if (t->audio) IAudioClient_Stop(t->audio);
        if (t->input) IAudioCaptureClient_Release(t->input);
        if (t->audio) IAudioClient_Release(t->audio);
        if (t->ready) CloseHandle(t->ready);
    }
    if (com) CoUninitialize();
    return 0;
}
void tape_capture_stop(void) {
    Recorder *r=active;
    if (!r) return;
    if (r->thread) {
        SetEvent(r->stop);
        WaitForSingleObject(r->thread,INFINITE);
        CloseHandle(r->thread);
    }
    if (r->target) CloseHandle(r->target);
    if (r->stop) CloseHandle(r->stop);
    if (r->opened) CloseHandle(r->opened);
    SecureZeroMemory(r,sizeof(*r)); free(r); active=NULL;
}
int tape_capture_start(SLICE(bundle)) {
    if (active || !bundleN || !supports_loopback() || tape_permission(1,false)!=1) return 0;
    WCHAR *path=WIDE(bundle);
    if (!path) return 0;
    HANDLE target=target_process(path);
    free(path);
    if (!target) return 0;
    Recorder *r=calloc(1,sizeof(*r));
    if (!r) { CloseHandle(target); return 0; }
    r->target=target;
    active=r;
    r->opened=CreateEventW(NULL,TRUE,FALSE,NULL);
    r->stop=CreateEventW(NULL,TRUE,FALSE,NULL);
    if (r->opened && r->stop) r->thread=CreateThread(NULL,0,capture,r,0,NULL);
    if (r->thread && WaitForSingleObject(r->opened,8000)==WAIT_OBJECT_0 && r->running) return 1;
    tape_capture_stop();
    return 0;
}
void tape_capture_pause(bool pause) {
    Recorder *r=active;
    if (!r) return;
    AcquireSRWLockExclusive(&r->lock);
    r->paused=pause;
    r->origin=now(); r->cursor=0;
    for (int i=0; i<2; ++i) {
        r->tracks[i].tail=0;
        SecureZeroMemory(r->tracks[i].pcm,sizeof(r->tracks[i].pcm));
    }
    ReleaseSRWLockExclusive(&r->lock);
}
int tape_capture_read(unsigned char *mic,size_t ml,unsigned char *remote,size_t rl) {
    Recorder *r=active;
    if (!r || !mic || !remote) return -1;
    AcquireSRWLockExclusive(&r->lock);
    uint64_t end=min(r->tracks[0].tail,r->tracks[1].tail);
    int frames=r->failed ? -1 : (int)min(min(ml,rl)/2,end-r->cursor);
    for (int i=0; i<frames; ++i) {
        size_t pos=(r->cursor++)%FRAMES;
        memcpy(mic+i*2,&r->tracks[0].pcm[pos],2);
        memcpy(remote+i*2,&r->tracks[1].pcm[pos],2);
    }
    ReleaseSRWLockExclusive(&r->lock);
    return frames;
}
