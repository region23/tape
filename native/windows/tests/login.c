// Standalone Win32 fixture. Do not touch the registry or launch Settings.
#include "../host.h"
#include <assert.h>

static const WCHAR exe[]=L"C:\\Тест Tape\\Tape.exe";
static WCHAR saved[261];
static DWORD length, writes;
static bool truncated, denied;

static DWORD module(WCHAR *path,DWORD cap) {
    if (truncated || cap<ARRAYSIZE(exe)) return cap;
    memcpy(path,exe,sizeof(exe));
    return ARRAYSIZE(exe)-1;
}
static LSTATUS read_login(WCHAR *buf,DWORD *size) {
    if (!length) return ERROR_FILE_NOT_FOUND;
    if (*size<length) return ERROR_MORE_DATA;
    *size=length;
    memcpy(buf,saved,length);
    return ERROR_SUCCESS;
}
static LSTATUS write_login(const WCHAR *buf,DWORD size) {
    if (denied) return ERROR_ACCESS_DENIED;
    assert(size<=sizeof(saved));
    if (size) memcpy(saved,buf,size);
    length=size;
    writes++;
    return ERROR_SUCCESS;
}

#define GetModuleFileNameW(h,p,c) module(p,c)
#define RegGetValueW(h,k,n,f,t,b,s) ((void)(k),read_login(b,s))
#define RegSetKeyValueW(h,k,n,t,b,s) write_login(b,s)
#define RegDeleteKeyValueW(h,k,n) write_login(NULL,0)
#define ShellExecuteW(...) ((HINSTANCE)33)
#include "../shell.c"
HWND tape_windows[2];

int main(void) {
    assert(tape_login(0)==0 && tape_login(2)==0 && !writes);
    denied=true;
    assert(tape_login(1)==-1 && !writes);
    denied=false;
    assert(tape_login(1)==1 && tape_login(1)==1 && writes==1);
    assert(!wcscmp(saved,L"\"C:\\Тест Tape\\Tape.exe\""));
    saved[1]=L'D';
    for (int i=0;i<3;i++) assert(tape_login(i)==-2);
    assert(writes==1 && saved[1]==L'D');
    saved[1]=L'C';
    assert(tape_login(2)==0 && !length && writes==2);
    truncated=true;
    assert(tape_login(1)==-1 && tape_login(3)==0 && writes==2);
    return 0;
}
