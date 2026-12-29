#include "host.h"
#include <shlobj.h>
#include <commdlg.h>
#include <mmsystem.h>
#include <wincred.h>
#include <commctrl.h>

static HWND owner(void) {
    return IsWindowVisible(tape_windows[1]) ? tape_windows[1] : NULL;
}
size_t choose_path(int tag,char *out,size_t cap) {
    WCHAR path[32768]={0};
    if (tag==-2) {
        BROWSEINFOW b={.hwndOwner=owner(),.lpszTitle=L"Папка встреч",.ulFlags=BIF_RETURNONLYFSDIRS|BIF_NEWDIALOGSTYLE};
        PIDLIST_ABSOLUTE folder=SHBrowseForFolderW(&b);
        if (!folder) return 0;
        BOOL ok=SHGetPathFromIDListW(folder,path);
        CoTaskMemFree(folder);
        if (!ok) return 0;
    } else {
        OPENFILENAMEW p={.lStructSize=sizeof(p),.hwndOwner=owner(),.lpstrFile=path,.nMaxFile=ARRAYSIZE(path),
            .lpstrFilter=tag==-3 ? L"Приложения\0*.exe\0" : L"Аудио\0*.wav;*.mp3;*.m4a;*.ogg;*.flac;*.aac;*.opus;*.webm\0",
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
    if (attrs!=INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY))
        ShellExecuteW(owner(),L"open",s,NULL,NULL,SW_SHOWNORMAL);
    free(s);
}
bool tape_confirm(SLICE(title),SLICE(detail),SLICE(yes)) {
    WCHAR *s=WIDE(title), *text=WIDE(detail), *ok=WIDE(yes);
    int choice=IDCANCEL;
    TASKDIALOG_BUTTON buttons[]={{IDCANCEL,L"Отмена"},{IDYES,ok}};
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

bool tape_preview(SLICE(path),uint64_t start,uint64_t end) {
    static MCIDEVICEID id;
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

// There is no EventKit, AX or installed Native Messaging host on this target.
// Report unavailable rather than infer a call from an open window or URL.
size_t tape_events(int64_t start,char *out,size_t cap) { (void)start; (void)out; (void)cap; return 0; }
int32_t tape_bridge_read(unsigned char *out,size_t n) { (void)out; (void)n; return 0; }
bool tape_bridge_send(SLICE(command)) { (void)command; (void)commandN; return false; }
void tape_bridge_close(void) {}
int32_t tape_call_state(SLICE(bundle)) { (void)bundle; (void)bundleN; return 0; }
