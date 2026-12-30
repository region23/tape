#include "host.h"
#include <objbase.h>
#include <propidl.h>
#include <mfplay.h>
#include <shlobj.h>
#include <commdlg.h>
#include <mmsystem.h>
#include <wincred.h>
#include <commctrl.h>
#include <tlhelp32.h>

static bool tape_english;

bool tape_system_english(void) {
    return PRIMARYLANGID(GetUserDefaultUILanguage()) != LANG_RUSSIAN;
}

void tape_localize(bool english) {
    tape_english = english;
}

static HWND owner(void) {
    return IsWindowVisible(tape_windows[1]) ? tape_windows[1] : NULL;
}

// Portable Win32 builds have no MSIX StartupTask. Only the user's switch
// writes this per-user registration. Leave Windows startup policy untouched.
int tape_login(int command) {
    if (command==3) {
        return (INT_PTR)ShellExecuteW(owner(),L"open",L"ms-settings:startupapps",NULL,NULL,SW_SHOWNORMAL)>32 ? 0 : -1;
    }
    if (command<0 || command>2) return -1;
    static const WCHAR key[]=L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
    // The documented limit is 260 characters, including the two quotes.
    WCHAR path[261], current[261];
    DWORD len=GetModuleFileNameW(NULL,path+1,ARRAYSIZE(path)-2);
    if (!len || len>=ARRAYSIZE(path)-2) return -1;
    path[0]=path[len+1]=L'"';
    path[len+2]=0;
    DWORD bytes=(len+3)*sizeof(WCHAR), size=sizeof(current);
    LSTATUS result=RegGetValueW(HKEY_CURRENT_USER,key,L"Tape",RRF_RT_REG_SZ|RRF_NOEXPAND,NULL,current,&size);
    if (result==ERROR_FILE_NOT_FOUND || result==ERROR_PATH_NOT_FOUND) {
        if (command!=1) return 0;
        if (RegSetKeyValueW(HKEY_CURRENT_USER,key,L"Tape",REG_SZ,path,bytes)!=ERROR_SUCCESS) return -1;
    } else {
        if (result==ERROR_MORE_DATA || result==ERROR_UNSUPPORTED_TYPE) return -2;
        if (result!=ERROR_SUCCESS) return -1;
        // Never modify an entry that targets another copy or has arguments.
        if (bytes!=size || memcmp(path,current,size)) return -2;
        if (command!=2) return 1;
        if (RegDeleteKeyValueW(HKEY_CURRENT_USER,key,L"Tape")!=ERROR_SUCCESS) return -1;
    }
    return tape_login(0);
}

size_t choose_path(int tag,char *out,size_t cap) {
    WCHAR path[32768]={0};
    if (tag==-2) {
        BROWSEINFOW b={.hwndOwner=owner(),.lpszTitle=tape_english ? L"Meetings folder" : L"Папка встреч",.ulFlags=BIF_RETURNONLYFSDIRS|BIF_NEWDIALOGSTYLE};
        PIDLIST_ABSOLUTE folder=SHBrowseForFolderW(&b);
        if (!folder) return 0;
        BOOL ok=SHGetPathFromIDListW(folder,path);
        CoTaskMemFree(folder);
        if (!ok) return 0;
    } else {
        OPENFILENAMEW p={.lStructSize=sizeof(p),.hwndOwner=owner(),.lpstrFile=path,.nMaxFile=ARRAYSIZE(path),
            .lpstrFilter=tag==-3 ? (tape_english ? L"Apps\0*.exe\0" : L"Приложения\0*.exe\0") :
                tape_english ? L"Audio and video\0*.wav;*.mp3;*.m4a;*.mp4;*.mov;*.ogg;*.flac;*.aac;*.opus;*.aiff;*.aif;*.m4v;*.3gp;*.mkv;*.webm;*.avi;*.wmv;*.wma;*.asf;*.ts;*.mts;*.m2ts;*.mpg;*.mpeg\0" :
                L"Аудио и видео\0*.wav;*.mp3;*.m4a;*.mp4;*.mov;*.ogg;*.flac;*.aac;*.opus;*.aiff;*.aif;*.m4v;*.3gp;*.mkv;*.webm;*.avi;*.wmv;*.wma;*.asf;*.ts;*.mts;*.m2ts;*.mpg;*.mpeg\0",
            .Flags=OFN_EXPLORER|OFN_NOCHANGEDIR|OFN_PATHMUSTEXIST|OFN_FILEMUSTEXIST|OFN_DONTADDTORECENT};
        if (!GetOpenFileNameW(&p)) return 0;
    }
    return utf8(path,out,cap);
}
size_t tape_app_name(SLICE(bundle),char *out,size_t cap) {
    WCHAR *s=WIDE(bundle);
    if (!s) return 0;
    WCHAR *name=wcsrchr(s,L'\\'); name=name ? name+1 : s;
    WCHAR *ext=wcsrchr(name,L'.');
    if (ext && !_wcsicmp(ext,L".exe")) *ext=0;
    size_t n=utf8(name,out,cap);
    free(s); return n;
}
void tape_open(SLICE(path)) {
    WCHAR *s=WIDE(path);
    if (!s) return;
    DWORD attrs=GetFileAttributesW(s);
    const WCHAR *ext=wcsrchr(s,L'.');
    // Folders and Tape's own Markdown results only, never another file type.
    if (attrs!=INVALID_FILE_ATTRIBUTES && ((attrs & FILE_ATTRIBUTE_DIRECTORY) || (ext && !_wcsicmp(ext,L".md"))))
        ShellExecuteW(owner(),L"open",s,NULL,NULL,SW_SHOWNORMAL);
    free(s);
}
// Only Tape's own public pages, never a file or another scheme.
void tape_browse(SLICE(url)) {
    WCHAR *s=WIDE(url);
    if (!s) return;
    if (!wcsncmp(s,L"https://",8)) ShellExecuteW(owner(),L"open",s,NULL,NULL,SW_SHOWNORMAL);
    free(s);
}
// Cancelled processing: end only the helpers this process has started.
void tape_end_children(void) {
    HANDLE list=CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS,0);
    PROCESSENTRY32W p={.dwSize=sizeof(p)};
    if (list==INVALID_HANDLE_VALUE) return;
    FILETIME own, born, a, b, c;
    GetProcessTimes(GetCurrentProcess(),&own,&a,&b,&c);
    for (BOOL ok=Process32FirstW(list,&p); ok; ok=Process32NextW(list,&p)) {
        if (p.th32ParentProcessID!=GetCurrentProcessId()) continue;
        HANDLE child=OpenProcess(PROCESS_TERMINATE|PROCESS_QUERY_LIMITED_INFORMATION,FALSE,p.th32ProcessID);
        if (!child) continue;
        // A reused parent id belongs to processes older than this one.
        if (GetProcessTimes(child,&born,&a,&b,&c) && CompareFileTime(&born,&own)>=0) TerminateProcess(child,1);
        CloseHandle(child);
    }
    CloseHandle(list);
}
bool tape_confirm(SLICE(title),SLICE(detail),SLICE(yes)) {
    WCHAR *s=WIDE(title), *text=WIDE(detail), *ok=WIDE(yes);
    int choice=IDCANCEL;
    TASKDIALOG_BUTTON buttons[]={{IDCANCEL,tape_english ? L"Cancel" : L"Отмена"},{IDYES,ok}};
    TASKDIALOGCONFIG c={.cbSize=sizeof(c),.hwndParent=owner(),.pszWindowTitle=L"Tape",.pszMainInstruction=s,
        .pszContent=text,.cButtons=2,.pButtons=buttons,.nDefaultButton=IDCANCEL,.dwFlags=TDF_ALLOW_DIALOG_CANCELLATION};
    HMODULE controls=GetModuleHandleW(L"comctl32.dll");
    typedef HRESULT (WINAPI *Dialog)(const TASKDIALOGCONFIG *,int *,int *,BOOL *);
    Dialog dialog=(Dialog)GetProcAddress(controls,"TaskDialogIndirect");
    if (!dialog || FAILED(dialog(&c,&choice,NULL,NULL)))
        choice=MessageBoxW(owner(),text,s,MB_YESNO|MB_DEFBUTTON2|MB_ICONQUESTION|MB_SETFOREGROUND);
    free(s); free(text); free(ok);
    return choice==IDYES;
}

// Credential Manager normalizes target case. Encode bytes as hex so URL paths
// that differ only by case cannot share a credential.
int tape_secret(int mode,SLICE(base),SLICE(key),char *out,size_t cap) {
    if (!baseN || baseN>(CRED_MAX_GENERIC_TARGET_NAME_LENGTH-8)/2) return -1;
    static const WCHAR hex[]=L"0123456789abcdef";
    WCHAR target[CRED_MAX_GENERIC_TARGET_NAME_LENGTH+1]=L"Tape/";
    for (size_t i=0; i<baseN; i++) {
        unsigned b=(unsigned char)base[i];
        target[5+i*2]=hex[b>>4]; target[6+i*2]=hex[b&15];
    }
    if (mode==2) return CredDeleteW(target,CRED_TYPE_GENERIC,0) || GetLastError()==ERROR_NOT_FOUND ? 0 : -1;
    if (mode==1) {
        if (!keyN || keyN>CRED_MAX_CREDENTIAL_BLOB_SIZE) return -1;
        CREDENTIALW c={.Type=CRED_TYPE_GENERIC,.TargetName=target,.UserName=L"Tape",
            .CredentialBlob=(LPBYTE)key,.CredentialBlobSize=(DWORD)keyN,.Persist=CRED_PERSIST_LOCAL_MACHINE};
        return CredWriteW(&c,0) ? 0 : -1;
    }
    CREDENTIALW *c=NULL;
    if (!CredReadW(target,CRED_TYPE_GENERIC,0,&c)) return GetLastError()==ERROR_NOT_FOUND ? 0 : -1;
    int n=c->CredentialBlobSize<=cap ? (int)c->CredentialBlobSize : -1;
    if (n>0) memcpy(out,c->CredentialBlob,n);
    SecureZeroMemory(c->CredentialBlob,c->CredentialBlobSize);
    CredFree(c);
    return n;
}

// MCI guesses the length of a VBR file and seeks to a wrong place, so the MP3 of
// a meeting plays through Media Foundation. Editions of Windows without it only
// lose this button. Calls return before they take effect.
static IMFPMediaPlayer *meeting;
static bool wanted, started, waiting;
static uint64_t target;
static ULONGLONG target_until;
static const GUID ticks; // MFP_POSITIONTYPE_100NS
static void meeting_close(void) {
    if (!meeting) return;
    IMFPMediaPlayer_Shutdown(meeting);
    IMFPMediaPlayer_Release(meeting);
    meeting=NULL;
}
static void meeting_seek(uint64_t ms) {
    PROPVARIANT to={.vt=VT_I8};
    to.hVal.QuadPart=(LONGLONG)ms*10000;
    target=ms; target_until=GetTickCount64()+400;
    waiting=FAILED(IMFPMediaPlayer_SetPosition(meeting,&ticks,&to)); // Not loaded yet.
}
static int64_t meeting_at(void) {
    PROPVARIANT at={0};
    if (FAILED(IMFPMediaPlayer_GetPosition(meeting,&ticks,&at))) return (int64_t)target;
    if (waiting) meeting_seek(target);
    return GetTickCount64()<target_until ? (int64_t)target : at.hVal.QuadPart/10000;
}
bool tape_preview(SLICE(path),uint64_t start,uint64_t end) {
    static MCIDEVICEID id;
    meeting_close();
    if (id) { mciSendCommandW(id,MCI_CLOSE,MCI_WAIT,0); id=0; }
    if (!pathN) return true;
    if (end<=start || end>UINT32_MAX) return false;
    WCHAR *s=WIDE(path);
    if (!s) return false;
    MCI_OPEN_PARMSW p={.lpstrDeviceType=L"waveaudio",.lpstrElementName=s};
    MCIERROR err=mciSendCommandW(0,MCI_OPEN,MCI_OPEN_TYPE|MCI_OPEN_ELEMENT|MCI_WAIT,(DWORD_PTR)&p);
    free(s);
    if (err) return false;
    id=p.wDeviceID;
    MCI_SET_PARMS config={.dwTimeFormat=MCI_FORMAT_MILLISECONDS};
    MCI_PLAY_PARMS play={.dwFrom=(DWORD)start,.dwTo=(DWORD)min(start+8000,end)};
    if (!mciSendCommandW(id,MCI_SET,MCI_SET_TIME_FORMAT|MCI_WAIT,(DWORD_PTR)&config) &&
        !mciSendCommandW(id,MCI_PLAY,MCI_FROM|MCI_TO,(DWORD_PTR)&play)) return true;
    mciSendCommandW(id,MCI_CLOSE,MCI_WAIT,0); id=0;
    return false;
}

// Commands are listed in desktop.blood.
int64_t tape_player(int command,SLICE(path),uint64_t ms) {
    if (command==1) {
        tape_preview("",0,0,0);
        static HRESULT (STDAPICALLTYPE *create)(LPCWSTR,BOOL,MFP_CREATION_OPTIONS,IMFPMediaPlayerCallback *,HWND,IMFPMediaPlayer **);
        if (!create) {
            HMODULE lib=LoadLibraryExW(L"mfplay.dll",NULL,LOAD_LIBRARY_SEARCH_SYSTEM32);
            if (lib) create=(void *)GetProcAddress(lib,"MFPCreateMediaPlayer");
        }
        WCHAR *s=WIDE(path);
        IMFPMediaItem *item=NULL;
        bool ok=s && create && SUCCEEDED(create(NULL,FALSE,0,NULL,NULL,&meeting)) &&
            SUCCEEDED(IMFPMediaPlayer_CreateMediaItemFromURL(meeting,s,TRUE,0,&item)) &&
            SUCCEEDED(IMFPMediaPlayer_SetMediaItem(meeting,item));
        if (item) IMFPMediaItem_Release(item);
        free(s);
        if (!ok) { meeting_close(); return -1; }
        if (wcsstr(GetCommandLineW(),L"--smoke")) IMFPMediaPlayer_SetMute(meeting,TRUE);
        target=0; target_until=0; waiting=false;
        if (ms) meeting_seek(ms);
    }
    if (!meeting) return -1;
    if (command==4) meeting_seek(ms);
    if (command==2) { IMFPMediaPlayer_Pause(meeting); wanted=false; }
    if (command==1 || command==3) {
        if (FAILED(IMFPMediaPlayer_Play(meeting))) return -1;
        wanted=true; started=false;
    }
    MFP_MEDIAPLAYER_STATE state=MFP_MEDIAPLAYER_STATE_EMPTY;
    IMFPMediaPlayer_GetState(meeting,&state);
    if (state==MFP_MEDIAPLAYER_STATE_PLAYING) started=true;
    // The end of the file stops the player and returns it to the beginning.
    else if (wanted && started && state==MFP_MEDIAPLAYER_STATE_STOPPED) { wanted=started=false; target=0; }
    return command==5 ? wanted : meeting_at();
}

// There is no EventKit or call detector on this target.
// Report unavailable rather than infer a call from an open window or URL.
size_t tape_events(int64_t start,char *out,size_t cap) { (void)start; (void)out; (void)cap; return 0; }
// Lists are paged on this target and a stopped stream ends the capture.
void tape_scroll(int tag,int x,int y,int w,int h,int content) { (void)tag; (void)x; (void)y; (void)w; (void)h; (void)content; }
int32_t tape_capture_missing(void) { return 0; }
int32_t tape_call_scan(char *out,size_t cap) { (void)out; (void)cap; return 0; }
int32_t tape_call_tabs(SLICE(bundle),char *out,size_t cap) { (void)bundle; (void)bundleN; (void)out; (void)cap; return -1; }
