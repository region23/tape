// Win32 host for Desktop. Blood supplies the layout, accessibility labels,
// action IDs, state, timing and drawing primitives.
#include "host.h"
#include <bcrypt.h>
#include <commctrl.h>
#include <windowsx.h>
#include <objbase.h>
#include <oleacc.h>
#include <stdio.h>
#ifdef _MSC_VER
#pragma comment(linker, "/entry:mainCRTStartup")
#endif

// Blood owns file I/O and lifetime. Keep platform SHA-256 state local to the caller.
BCRYPT_HASH_HANDLE tape_sha256_create(void) {
    BCRYPT_HASH_HANDLE ctx = NULL;
    if (BCryptCreateHash(BCRYPT_SHA256_ALG_HANDLE, &ctx, NULL, 0, NULL, 0, 0) < 0) return NULL;
    return ctx;
}
bool tape_sha256_update(BCRYPT_HASH_HANDLE ctx, const uint8_t *bytes, size_t n) {
    return n <= UINT32_MAX && BCryptHashData(ctx, (PUCHAR)bytes, (ULONG)n, 0) >= 0;
}
bool tape_sha256_finish(BCRYPT_HASH_HANDLE ctx, uint8_t *digest, size_t n) {
    return n == 32 && BCryptFinishHash(ctx, digest, (ULONG)n, 0) >= 0;
}
void tape_sha256_destroy(BCRYPT_HASH_HANDLE ctx) { BCryptDestroyHash(ctx); }

HWND tape_windows[2];
typedef struct {
    HWND h;
    int kind, tag, group;
    RECT rect, asked;
    WCHAR *value, *tip;
    bool hidden, checked, hovered;
    uint8_t levels[22];
    bool silent;
    int32_t cuts[5];
    int cut_count;
} Widget;
typedef struct {
    Widget items[256];
    int count, w, h, group;
    HWND tooltip;
    bool hidden;
} Form;
// With the UTF-8 code page the edit control breaks Cyrillic words anywhere.
static bool blank(WCHAR c) { return c==L' ' || c==L'\t' || c==L'\r' || c==L'\n'; }
static int CALLBACK word_break(LPWSTR s,int i,int n,int code) {
    if (code==WB_ISDELIMITER) return i<n && blank(s[i]);
    if (code==WB_LEFT) {
        while (i>0 && blank(s[i-1])) --i;
        while (i>0 && !blank(s[i-1])) --i;
    } else {
        while (i<n && !blank(s[i])) ++i;
        while (i<n && blank(s[i])) ++i;
    }
    return i;
}
static Form forms[2];
static int current, submit, cancel;
static HWND editor;
// An edit control breaks lines only at CR LF, Blood uses LF.
static WCHAR *lines(WCHAR *s,bool add) {
    if (!s) return NULL;
    WCHAR *out=calloc(wcslen(s)*2+1,sizeof(WCHAR)), *to=out;
    for (WCHAR *p=s; out && *p; ++p) {
        if (*p==L'\r') continue;
        if (add && *p==L'\n') *to++=L'\r';
        *to++=*p;
    }
    free(s);
    return out;
}
static HFONT fonts[35];
static HBRUSH bg, side;
static bool dark, smoke;
static int dpi, actions[64], queued;
static UINT tray_restart;

static int px(int n) { return MulDiv(n,dpi,96); }
static COLORREF surface(void) { return dark ? 0x252423 : 0xfafafa; }
static COLORREF sidebar(void) { return dark ? 0x302e2d : 0xf0eeec; }
static COLORREF ink(void) { return dark ? 0xfafafa : 0x231e19; }
static COLORREF secondary(void) { return dark ? 0xccc9c8 : 0x71665d; }
static void post(int tag) {
    if (tag && queued < (int)ARRAYSIZE(actions)) actions[queued++] = tag;
}
static Widget *lookup(int tag) {
    for (int j=1; j>=0; --j)
        for (int i=0; i<forms[j].count; i++)
            if (forms[j].items[i].tag == tag) return &forms[j].items[i];
    return NULL;
}
static bool button(int k) { return (k>=4 && k<=9) || k==15 || k==24 || (k>=26 && k<=28) || k==31 || k==33; }
// Blood lays out the smallest window. The sidebar keeps its width, to its right
// wide controls stretch and those of the right column stay at the right edge.
static void anchor(HWND win,Widget *v) {
    RECT r=v->asked, client;
    if (win==tape_windows[1]) {
        GetClientRect(win,&client);
        int dx=max(0,client.right-px(forms[1].w)), dy=max(0,client.bottom-px(forms[1].h));
        int w=r.right-r.left;
        if (r.left<px(212)) {
            if (r.bottom-r.top>=px(forms[1].h)) r.bottom+=dy;
            else if (r.top>=px(450) || (v->tag>=160 && v->tag<=165)) OffsetRect(&r,0,dy);
        } else {
            if (w>=px(button(v->kind) ? 400 : 170)) r.right+=dx;
            else if (r.left>=px(440)) OffsetRect(&r,dx,0);
            if (v->kind==21 || (v->kind==29 && r.bottom-r.top>px(100))) r.bottom+=dy;
            if (v->tag==102 || v->tag==38) OffsetRect(&r,0,dy);
        }
    }
    v->rect=r;
    if (!v->h) return;
    if (v->kind==10 || v->kind==11 || v->kind==21 || v->kind==32) InflateRect(&r,-px(3),-px(5));
    // Keep the full field border, reserving 32 + 8 points for the copy button.
    if (v->kind==32) r.right-=px(40);
    if (v->kind==12 || v->kind==19) r.bottom+=px(200);
    MoveWindow(v->h,r.left,r.top,r.right-r.left,r.bottom-r.top,TRUE);
}
static void rounded(HDC dc, RECT b, int radius, COLORREF fill, COLORREF edge) {
    HBRUSH brush = CreateSolidBrush(fill);
    HPEN pen = CreatePen(PS_SOLID,1,edge);
    HGDIOBJ ob = SelectObject(dc,brush), op = SelectObject(dc,pen);
    RoundRect(dc,b.left,b.top,b.right,b.bottom,radius,radius);
    SelectObject(dc,ob); SelectObject(dc,op);
    DeleteObject(brush); DeleteObject(pen);
}
static const WCHAR *symbol(const WCHAR *name) {
    static const struct { const WCHAR *key, *icon; } symbols[] = {
        {L"plus", L"\ue710"}, {L"trash",L"\ue74d"}, {L"pencil",L"\ue70f"},
        {L"folder.badge.plus",L"\ue8f4"}, {L"person.crop.circle",L"\ue77b"},
        {L"play.fill",L"\ue768"}, {L"pause.fill",L"\ue769"}, {L"stop.fill",L"\ue71a"},
        {L"circle.fill",L"\ue7c8"}, {L"clock.arrow.circlepath",L"\ue81c"},
        {L"clock",L"\ue823"}, {L"mic",L"\ue720"}, {L"speaker.wave.2",L"\ue767"},
        {L"waveform",L"\ue9d9"}, {L"gearshape",L"\ue713"}, {L"folder",L"\ue8b7"},
        {L"square.and.arrow.down",L"\ue896"}, {L"globe",L"\ue774"},
        {L"arrow.clockwise",L"\ue72c"}, {L"arrow.counterclockwise",L"\ue7a7"},
        {L"power",L"\ue7e8"}, {L"checkmark.shield",L"\ue72e"}, {L"person.2",L"\ue716"},
        {L"sparkles",L"\ue8bc"}, {L"macwindow",L"\ue737"}, {L"calendar",L"\ue787"},
        {L"chevron.left",L"\ue76b"},{L"chevron.right",L"\ue76c"}, {L"xmark",L"\ue711"}, {L"xmark.circle",L"\uea39"},
        {L"checkmark",L"\ue73e"}, {L"checkmark.circle",L"\ue73e"}, {L"checkmark.circle.fill",L"\ue73e"},
        {L"arrow.up.forward.square",L"\ue8a7"}, {L"slider.horizontal.3",L"\ue9e9"},
        {L"doc.text",L"\ue8a5"}, {L"doc.on.doc",L"\ue8c8"}, {L"list.clipboard",L"\ue9d5"}, {L"text.badge.checkmark",L"\ue9d5"},
        {L"ellipsis.circle",L"\ue712"}, {L"list.bullet.rectangle",L"\ue8fd"}, {L"person.wave.2",L"\ue720"},
        {L"info.circle",L"\ue946"}, {L"paperplane",L"\ue724"}, {L"chevron.left.forwardslash.chevron.right",L"\ue943"}
    };
    for (unsigned i=0; i<ARRAYSIZE(symbols); ++i)
        if (!wcscmp(name,symbols[i].key)) return symbols[i].icon;
    return L"";
}
static void paint_widget(DRAWITEMSTRUCT *d) {
    Widget *v = (Widget *)GetWindowLongPtrW(d->hwndItem,GWLP_USERDATA);
    if (!v) return;
    int k = v->kind, saved = SaveDC(d->hDC);
    RECT r = d->rcItem;
    HDC dc = d->hDC;
    bool row = k==7 || k==8, icon = k==15 || k==16 || k==24 || (k>=26 && k<=28) || k==33;
    bool accent = k==5 || k==6 || k==8 || k==24;
    bool disabled = d->itemState & ODS_DISABLED;
    bool left = GetParent(v->h)==tape_windows[1] && v->rect.left < px(211);
    COLORREF color = accent ? 0xffffff : k==1 || k==16 ? secondary() : ink();
    FillRect(dc,&r,k==33 ? (dark ? side : GetStockObject(WHITE_BRUSH)) : left ? side : bg);
    if (k==25) {
        int mid=r.bottom/2;
        COLORREF tint=!wcscmp(v->value,L"blue") ? RGB(30,133,244) : RGB(158,72,214);
        if (v->silent) {
            SetDCBrushColor(dc,RGB(239,49,56));
            FillRect(dc,&(RECT){0,mid-px(1),r.right,mid+px(1)},GetStockObject(DC_BRUSH));
        } else for (int i=0;i<22;i++) {
            int h=px(max(2,v->levels[i])), x=px(2+3*i);
            SetDCBrushColor(dc,v->levels[i] ? tint : dark ? 0x686868 : 0xbebebe);
            FillRect(dc,&(RECT){x,mid-h/2,x+px(2),mid-h/2+h},GetStockObject(DC_BRUSH));
        }
    } else if (k==9) {
        InflateRect(&r,-px(2),-px(2));
        COLORREF fill = disabled ? 0xb0aead : v->checked ? 0xcc6700 : 0x898887;
        rounded(dc,r,px(22),fill,fill);
        int x = v->checked ? r.right-px(18) : r.left+px(2);
        rounded(dc,(RECT){x,r.top+px(2),x+px(16),r.bottom-px(2)},px(16),0xffffff,0xffffff);
    } else {
        if (k==33) {
            color=secondary();
            if (v->hovered || (d->itemState & ODS_FOCUS)) color=dark ? RGB(92,170,255) : RGB(0,104,197);
            if (d->itemState & ODS_SELECTED) color=ink();
            if (!wcscmp(v->value,L"checkmark")) color=dark ? RGB(60,214,119) : RGB(0,115,53);
        } else if (button(k) && (accent || k==4 || (d->itemState & ODS_SELECTED))) {
            COLORREF fill = k==5 ? RGB(211,40,47) : accent ? RGB(0,104,197)
                : dark ? 0x474442 : 0xffffff;
            if (d->itemState & ODS_SELECTED) fill = accent ? 0x984900 : 0xa39e99;
            if (disabled) fill = dark ? 0x4a4745 : 0xe2dfdd;
            rounded(dc,r,px(k==24 ? 32 : 12),fill,accent ? fill : 0xa8a5a2);
        }
        if (k==27) color = dark ? 0x8a8785 : 0xaca8a5;
        if (k==28) color = RGB(0,104,197);
        if (k==31) color = *v->value ? secondary() : dark ? RGB(92,170,255) : RGB(0,104,197);
        if (k==23 || k==26) color = dark ? RGB(60,214,119) : RGB(0,115,53);
        SetTextColor(dc,disabled ? secondary() : color);
        SetBkMode(dc,TRANSPARENT);
        SelectObject(dc,fonts[k]);
        WCHAR label[2048];
        GetWindowTextW(d->hwndItem,label,ARRAYSIZE(label));
        UINT style = DT_NOPREFIX | DT_END_ELLIPSIS | DT_SINGLELINE | DT_VCENTER;
        if (icon || (button(k) && k!=31 && v->value && *v->value)) {
            SIZE extent;
            GetTextExtentPoint32W(dc,label,(int)wcslen(label),&extent);
            RECT glyph = r;
            if (!icon) {
                glyph.left = row ? px(10) : max(px(4),(r.right-extent.cx-px(24))/2);
                glyph.right = glyph.left + px(20);
                r.left = glyph.right + px(5);
            }
            SelectObject(dc,fonts[25]);
            if (!disabled && k==4 && !wcscmp(v->value,L"circle.fill")) SetTextColor(dc,RGB(238,20,40));
            DrawTextW(dc,symbol(v->value),-1,&glyph,style|DT_CENTER);
            SetTextColor(dc,disabled ? secondary() : color);
            SelectObject(dc,fonts[k]);
        } else if (button(k) && !row && k!=31) style |= DT_CENTER;
        if (!button(k) && r.bottom > px(34)) style = DT_NOPREFIX | DT_WORD_ELLIPSIS | DT_WORDBREAK;
        if (!icon) DrawTextW(dc,label,-1,&r,style);
    }
    if (d->itemState & ODS_FOCUS) DrawFocusRect(dc,&d->rcItem);
    RestoreDC(dc,saved);
}

static void paint_background(HWND win,HDC dc) {
    Form *f = &forms[win==tape_windows[1]];
    RECT client;
    GetClientRect(win,&client);
    FillRect(dc,&client,bg);
    for (int i=0; i<f->count; ++i) {
        Widget *v = &f->items[i];
        if (v->hidden) continue;
        RECT r = v->rect;
        if (v->kind==10 || v->kind==11 || v->kind==21 || v->kind==32)
            rounded(dc,r,px(10),dark ? sidebar() : 0xffffff,dark ? 0x585453 : 0xcbcac9);
        if (v->h) continue;
        if (v->kind==17) FillRect(dc,&r,side);
        if (v->kind==18) rounded(dc,r,px(16),surface(),dark ? 0x4b4945 : 0xe1dfdc);
        if (v->kind==13) {
            SetDCBrushColor(dc,dark ? 0x4b4945 : 0xdbd9d7);
            FillRect(dc,&r,GetStockObject(DC_BRUSH));
        }
        if (v->kind==29) {
            WCHAR *glyph=wcschr(v->value,L' ');
            COLORREF c = !wcsncmp(v->value,L"blue",4) ? RGB(0,104,197) : !wcsncmp(v->value,L"orange",6) ? RGB(204,98,0) :
                !wcsncmp(v->value,L"green",5) ? RGB(27,122,61) : RGB(130,130,136);
            if (glyph) {
                rounded(dc,r,r.right-r.left,c,c);
                SetTextColor(dc,0xffffff);
                SetBkMode(dc,TRANSPARENT);
                HGDIOBJ old=SelectObject(dc,fonts[25]);
                DrawTextW(dc,symbol(glyph+1),-1,&r,DT_NOPREFIX|DT_SINGLELINE|DT_CENTER|DT_VCENTER);
                SelectObject(dc,old);
            } else rounded(dc,r,px(16),win==tape_windows[1] && r.left<px(211) ? sidebar() : surface(),c);
        }
        if (v->kind==14) {
            COLORREF c = !wcscmp(v->value,L"red") ? 0x2820dc : !wcscmp(v->value,L"blue") ? 0xe65b07 :
                !wcscmp(v->value,L"orange") ? 0x0063da : !wcscmp(v->value,L"green") ? 0x328c00 :
                !wcscmp(v->value,L"ready") ? 0x3d7a1b : 0x969493;
            rounded(dc,r,r.right-r.left,c,c);
        }
    }
}

static LRESULT CALLBACK dispatch(HWND win,UINT msg,WPARAM wp,LPARAM lp) {
    if (tray_restart && msg==tray_restart && win==tape_windows[0]) { tray_attach(); return 0; }
    switch (msg) {
        case TRAY_MSG:
            if (lp==WM_LBUTTONUP || lp==WM_RBUTTONUP || lp==NIN_KEYSELECT) post(1);
            return 0;
        case WM_COMMAND: {
            Widget *v = lp ? (Widget *)GetWindowLongPtrW((HWND)lp,GWLP_USERDATA) : NULL;
            if (v && ((button(v->kind) && HIWORD(wp)==BN_CLICKED) ||
                      (v->kind==19 && HIWORD(wp)==CBN_SELCHANGE))) {
                if (v->kind==9) { v->checked = !v->checked; InvalidateRect(v->h,NULL,TRUE); }
                post(v->tag);
            }
            return 0;
        }
        case WM_HSCROLL:
            if (lp && LOWORD(wp)==TB_ENDTRACK) post(GetDlgCtrlID((HWND)lp));
            return 0;
        case WM_SETCURSOR: {
            Widget *v = (HWND)wp!=win ? (Widget *)GetWindowLongPtrW((HWND)wp,GWLP_USERDATA) : NULL;
            if (!v || (v->kind!=31 && v->kind!=33)) break;
            SetCursor(LoadCursorW(NULL,IDC_HAND));
            return TRUE;
        }
        case WM_ERASEBKGND: paint_background(win,(HDC)wp); return 1;
        case WM_PRINTCLIENT: paint_background(win,(HDC)wp); return 0;
        case WM_CTLCOLORSTATIC: {
            // Read-only edits receive WM_CTLCOLORSTATIC instead of WM_CTLCOLOREDIT.
            Widget *v=lookup(GetDlgCtrlID((HWND)lp));
            if (!v || v->kind!=32 || v->h!=(HWND)lp) {
                // A read-only combo forwards its inner edit's paint request.
                // Match the returned brush in both themes.
                SetTextColor((HDC)wp,ink());
                SetBkColor((HDC)wp,surface());
                return (LRESULT)bg;
            }
        }
        // fall through
        case WM_CTLCOLOREDIT:
        case WM_CTLCOLORLISTBOX:
            SetTextColor((HDC)wp,ink());
            SetBkColor((HDC)wp,dark ? sidebar() : 0xffffff);
            return (LRESULT)(dark ? side : GetStockObject(WHITE_BRUSH));
        case WM_DRAWITEM: paint_widget((DRAWITEMSTRUCT *)lp); return TRUE;
        case WM_ACTIVATE:
            if (!smoke && win==tape_windows[0] && LOWORD(wp)==WA_INACTIVE) ShowWindow(win,SW_HIDE);
            return 0;
        case WM_CLOSE: ShowWindow(win,SW_HIDE); return 0;
        case WM_GETMINMAXINFO:
            if (win==tape_windows[1] && forms[1].w) {
                RECT r={0,0,px(forms[1].w),px(forms[1].h)};
                AdjustWindowRectEx(&r,GetWindowLongW(win,GWL_STYLE),FALSE,GetWindowLongW(win,GWL_EXSTYLE));
                ((MINMAXINFO *)lp)->ptMinTrackSize=(POINT){r.right-r.left,r.bottom-r.top};
                return 0;
            }
            break;
        case WM_SIZE:
            if (win==tape_windows[1] && wp!=SIZE_MINIMIZED) {
                for (int i=0; i<forms[1].count; ++i) anchor(win,&forms[1].items[i]);
                InvalidateRect(win,NULL,TRUE);
            }
            return 0;
    }
    return DefWindowProcW(win,msg,wp,lp);
}

void tape_appearance(bool use_dark) {
    dark = use_dark;
    if (bg) DeleteObject(bg);
    if (side) DeleteObject(side);
    bg = CreateSolidBrush(surface()); side = CreateSolidBrush(sidebar());
    for (int j=0; j<2; ++j) if (tape_windows[j]) InvalidateRect(tape_windows[j],NULL,TRUE);
    for (int i=0; i<forms[1].count; ++i) {
        Widget *v=&forms[1].items[i];
        if (v->cut_count && v->h) InvalidateRect(v->h,NULL,FALSE);
    }
}

// The command's value and the copy glyph each need a separate accessible
// name. Remove the annotation before Windows can reuse the handle.
static void command_name(HWND h,const WCHAR *label) {
    IAccPropServices *props=NULL;
    if (FAILED(CoCreateInstance(&CLSID_AccPropServices,NULL,CLSCTX_INPROC_SERVER,
                                &IID_IAccPropServices,(void **)&props))) return;
    if (label) IAccPropServices_SetHwndPropStr(props,h,OBJID_CLIENT,CHILDID_SELF,PROPID_ACC_NAME,label);
    else IAccPropServices_ClearHwndProps(props,h,OBJID_CLIENT,CHILDID_SELF,&PROPID_ACC_NAME,1);
    IAccPropServices_Release(props);
}
static void clear(Form *f) {
    if (f->tooltip) DestroyWindow(f->tooltip);
    for (int i=0; i<f->count; ++i) {
        Widget *v = &f->items[i];
        if ((v->kind==32 || v->kind==33 || v->kind==34) && v->h) command_name(v->h,NULL);
        if (v->h) DestroyWindow(v->h);
        free(v->tip); free(v->value);
    }
    f->tooltip = NULL; f->hidden = false; f->count = f->group = 0;
}
static void shutdown_host(void) {
    tape_capture_stop();
    tray_detach();
    for (int j=0; j<2; ++j) { clear(&forms[j]); DestroyWindow(tape_windows[j]); }
    for (unsigned j=0; j<ARRAYSIZE(fonts); ++j) DeleteObject(fonts[j]);
    DeleteObject(bg); DeleteObject(side);
    CoUninitialize();
}
int tape_start(void) {
    if (FAILED(CoInitializeEx(NULL,COINIT_APARTMENTTHREADED))) return 0;
    SetProcessDPIAware();
    dpi = MulDiv(GetDpiForSystem(),92,100); // Same scale as on the Mac.
    INITCOMMONCONTROLSEX init = {sizeof(init),ICC_STANDARD_CLASSES|ICC_WIN95_CLASSES};
    InitCommonControlsEx(&init);
    WNDCLASSW cls = {.lpfnWndProc=dispatch,.hInstance=GetModuleHandleW(NULL),
        .hCursor=LoadCursorW(NULL,IDC_ARROW), .lpszClassName=L"TapeDesktop"};
    if (!RegisterClassW(&cls)) return 0;
    tape_appearance(false);
    for (int j=0; j<2; ++j) {
        DWORD flags = j ? WS_CAPTION|WS_SYSMENU|WS_MINIMIZEBOX|WS_MAXIMIZEBOX|WS_THICKFRAME : WS_POPUP|WS_BORDER;
        tape_windows[j] = CreateWindowExW(j ? WS_EX_APPWINDOW : WS_EX_TOOLWINDOW|WS_EX_TOPMOST,
            cls.lpszClassName,L"Tape",flags|WS_CLIPCHILDREN,0,0,0,0,NULL,NULL,cls.hInstance,NULL);
        if (!tape_windows[j]) return 0;
    }
    for (unsigned k=0; k<ARRAYSIZE(fonts); ++k) {
        int size = k==1 ? 13 : k==2 ? 17 : k==3 ? 25 : k==20 || k==25 ? 16 : k==22 ? 20 : 14;
        int weight = k==3 || k==22 ? FW_BOLD : k==2 || k==20 ? FW_SEMIBOLD : FW_NORMAL;
        fonts[k] = CreateFontW(-px(size),0,0,0,weight,0,0,0,DEFAULT_CHARSET,0,0,CLEARTYPE_QUALITY,
            k==32 ? FIXED_PITCH : DEFAULT_PITCH,k==25 ? L"Segoe MDL2 Assets" : k==32 ? L"Consolas" : L"Segoe UI");
    }
    atexit(shutdown_host);
    tray_restart = RegisterWindowMessageW(L"TaskbarCreated");
    // In a non-interactive guest session there is no Explorer tray. The smoke
    // entry point can still exercise real HWNDs and WM_PRINT in that session.
    bool attached = tray_attach();
    int argc = 0;
    WCHAR **args = CommandLineToArgvW(GetCommandLineW(),&argc);
    smoke = args && argc>1 && (!wcscmp(args[1],L"--smoke") || !wcscmp(args[1],L"--smoke-llm"));
    if (args) LocalFree(args);
    return attached || smoke;
}

void tape_view(int window,int w,int h,SLICE(title)) {
    Form *f = &forms[current=window];
    HWND win = tape_windows[window];
    if (window) editor = NULL;
    clear(f);
    WCHAR *caption = WIDE(title);
    SetWindowTextW(win,caption); free(caption);
    f->tooltip = CreateWindowExW(WS_EX_TOPMOST,TOOLTIPS_CLASSW,NULL,WS_POPUP|TTS_ALWAYSTIP|TTS_NOPREFIX,
        CW_USEDEFAULT,CW_USEDEFAULT,CW_USEDEFAULT,CW_USEDEFAULT,win,NULL,NULL,NULL);
    SendMessageW(f->tooltip,TTM_SETMAXTIPWIDTH,0,px(360));
    if (w!=f->w || h!=f->h) {
        f->w=w; f->h=h;
        RECT r = {0,0,px(w),px(h)}, work;
        AdjustWindowRectEx(&r,GetWindowLongW(win,GWL_STYLE),FALSE,GetWindowLongW(win,GWL_EXSTYLE));
        SystemParametersInfoW(SPI_GETWORKAREA,0,&work,0);
        int width = r.right-r.left, height = r.bottom-r.top;
        SetWindowPos(win,NULL,(work.left+work.right-width)/2,(work.top+work.bottom-height)/2,
            width,height,SWP_NOZORDER|SWP_NOACTIVATE);
    }
    InvalidateRect(win,NULL,TRUE);
}
void tape_show(int window) {
    if (window==-2) { ShowWindow(tape_windows[1],SW_HIDE); return; }
    if (window!=0) ShowWindow(tape_windows[0],SW_HIDE);
    if (window<0) return;
    HWND win = tape_windows[window];
    if (window==0 && !IsWindowVisible(win)) {
        POINT p={0}; RECT r;
        GetCursorPos(&p); GetWindowRect(win,&r);
        MONITORINFO m = {.cbSize=sizeof(m)};
        GetMonitorInfoW(MonitorFromPoint(p,MONITOR_DEFAULTTOPRIMARY),&m);
        int w=r.right-r.left, h=r.bottom-r.top;
        int x=max(m.rcWork.left,min(p.x-w/2,m.rcWork.right-w));
        int y=max(m.rcWork.top,min(p.y-h,m.rcWork.bottom-h));
        SetWindowPos(win,HWND_TOPMOST,x,y,w,h,SWP_NOACTIVATE);
    }
    ShowWindow(win,IsIconic(win) ? SW_RESTORE : SW_SHOW);
    // Guest-service launches may supply STARTF_USESHOWWINDOW | SW_HIDE.
    // Keep an actual HWND visible within the private, noninteractive desktop.
    if (smoke && !(GetWindowLongW(win,GWL_STYLE)&WS_VISIBLE))
        SetWindowPos(win,NULL,0,0,0,0,SWP_NOACTIVATE|SWP_NOZORDER|SWP_NOMOVE|SWP_NOSIZE|SWP_SHOWWINDOW);
    SetForegroundWindow(win);
    RedrawWindow(win,NULL,NULL,RDW_INVALIDATE|RDW_ERASE|RDW_ALLCHILDREN|RDW_UPDATENOW);
}
static bool displayed(HWND win) {
    if (!smoke) return IsWindowVisible(win);
    // IsWindowVisible also checks the guest agent's hidden desktop.
    return win && (GetWindowLongW(win,GWL_STYLE)&WS_VISIBLE) &&
        (win==tape_windows[0] || win==tape_windows[1] || displayed(GetParent(win)));
}
void tape_resize(int w,int h) {
    RECT r={0,0,px(w),px(h)};
    AdjustWindowRectEx(&r,GetWindowLongW(tape_windows[1],GWL_STYLE),FALSE,GetWindowLongW(tape_windows[1],GWL_EXSTYLE));
    SetWindowPos(tape_windows[1],NULL,0,0,r.right-r.left,r.bottom-r.top,SWP_NOMOVE|SWP_NOZORDER|SWP_NOACTIVATE);
}
bool tape_visible(int window) { return displayed(tape_windows[window]); }
void tape_group(int tag,bool hidden) {
    current=1; forms[1].group=tag; forms[1].hidden=hidden;
}
void tape_hide(int tag,bool hidden) {
    bool changed=false;
    for (int i=0; i<forms[1].count; ++i) {
        Widget *v=&forms[1].items[i];
        if ((v->group!=tag && v->tag!=tag) || v->hidden==hidden) continue;
        v->hidden=hidden; changed=true;
        if (v->h) ShowWindow(v->h,hidden ? SW_HIDE : SW_SHOWNA);
    }
    if (changed) InvalidateRect(tape_windows[1],NULL,TRUE);
}

static void tooltip(Widget *v,WCHAR *text) {
    if (!text || !*text) { free(text); return; }
    HWND win=GetParent(v->h);
    TOOLINFOW t={.cbSize=sizeof(t),.uFlags=TTF_IDISHWND|TTF_SUBCLASS,.hwnd=win,
        .uId=(UINT_PTR)v->h,.lpszText=text};
    SendMessageW(forms[win==tape_windows[1]].tooltip,v->tip ? TTM_UPDATETIPTEXTW : TTM_ADDTOOLW,0,(LPARAM)&t);
    free(v->tip); v->tip=text;
}
static LRESULT CALLBACK copy_hover(HWND h,UINT msg,WPARAM wp,LPARAM lp,UINT_PTR id,DWORD_PTR data) {
    Widget *v=(Widget *)data;
    if (msg==WM_MOUSEMOVE && !v->hovered) {
        TRACKMOUSEEVENT track={.cbSize=sizeof(track),.dwFlags=TME_LEAVE,.hwndTrack=h};
        if (TrackMouseEvent(&track)) {
            v->hovered=true;
            InvalidateRect(h,NULL,FALSE);
        }
    } else if (msg==WM_MOUSELEAVE && v->hovered) {
        v->hovered=false;
        InvalidateRect(h,NULL,FALSE);
    } else if (msg==WM_NCDESTROY) RemoveWindowSubclass(h,copy_hover,id);
    return DefSubclassProc(h,msg,wp,lp);
}
// Keep the native progress range and accessibility provider. Only a multi-file
// download needs custom painting. All positions share a single 0..10000 scale.
static void progress_shape(HDC dc,RECT r,bool first,bool last,COLORREF color) {
    int outer=min(r.bottom-r.top,r.right-r.left), inner=min(outer,px(4));
    if ((first || last) && outer>inner) {
        rounded(dc,r,outer,color,color);
        // Keep the outer cap intact and tighten the curve next to a gap.
        if (first) r.left+=(outer-inner+1)/2;
        if (last) r.right-=(outer-inner+1)/2;
    }
    rounded(dc,r,inner,color,color);
}
static void paint_progress(Widget *v,HDC dc) {
    RECT r;
    GetClientRect(v->h,&r);
    FillRect(dc,&r,bg);
    int width=r.right, height=min(r.bottom,px(8)), gap=px(3);
    int top=(r.bottom-height)/2;
    int filled=MulDiv(width,(int)SendMessageW(v->h,PBM_GETPOS,0,0),10000);
    COLORREF track=dark ? RGB(79,79,84) : RGB(220,221,225);
    COLORREF tint=dark ? RGB(92,170,255) : RGB(0,104,197);
    int left=0;
    for (int i=0; i<=v->cut_count; ++i) {
        int right=i==v->cut_count ? width : MulDiv(width,v->cuts[i],10000)-gap/2;
        if (right>left) {
            RECT part={left,top,right,top+height};
            bool first=i==0, last=i==v->cut_count;
            progress_shape(dc,part,first,last,filled>=right ? tint : track);
            if (filled>left && filled<right) {
                int saved=SaveDC(dc);
                if (saved) {
                    IntersectClipRect(dc,left,top,filled,part.bottom);
                    progress_shape(dc,part,first,last,tint);
                    RestoreDC(dc,saved);
                }
            }
        }
        left=right+gap;
    }
}
static LRESULT CALLBACK progress_proc(HWND h,UINT msg,WPARAM wp,LPARAM lp,UINT_PTR id,DWORD_PTR data) {
    Widget *v=(Widget *)data;
    if (msg==WM_NCDESTROY) RemoveWindowSubclass(h,progress_proc,id);
    if (v->cut_count) {
        if (msg==WM_ERASEBKGND) return TRUE;
        if (msg==WM_PAINT) {
            PAINTSTRUCT ps;
            HDC dc=BeginPaint(h,&ps);
            paint_progress(v,dc);
            EndPaint(h,&ps);
            return 0;
        }
        if (msg==WM_PRINTCLIENT || (msg==WM_PRINT && (lp&PRF_CLIENT))) {
            paint_progress(v,(HDC)wp);
            return 0;
        }
        if (msg==WM_SIZE) InvalidateRect(h,NULL,FALSE);
    }
    return DefSubclassProc(h,msg,wp,lp);
}
void tape_progress(int tag,int value,const int32_t *cuts,size_t count) {
    Widget *v=lookup(tag);
    if (!v || !v->h || v->kind!=34 || count>ARRAYSIZE(v->cuts) || (count && !cuts)) return;
    for (size_t i=0; i<count; ++i) {
        if (cuts[i]<=(i ? cuts[i-1] : 0) || cuts[i]>=10000) return;
    }
    if (count) memcpy(v->cuts,cuts,count*sizeof(*cuts));
    v->cut_count=(int)count;
    SendMessageW(v->h,PBM_SETPOS,max(0,min(value,10000)),0);
    InvalidateRect(v->h,NULL,FALSE);
}
void tape_set_icon(int tag,SLICE(label),SLICE(glyph)) {
    Widget *v=lookup(tag);
    if (!v || v->kind!=33 || !v->h) return;
    WCHAR *name=WIDE(label), *icon=WIDE(glyph);
    if (!name || !*name || !icon || !*icon) { free(name); free(icon); return; }
    free(v->value);
    v->value=icon;
    SetWindowTextW(v->h,name);
    command_name(v->h,name);
    tooltip(v,name);
    InvalidateRect(v->h,NULL,FALSE);
}
void tape_enable(int tag,bool enabled,SLICE(reason)) {
    Widget *v=lookup(tag);
    if (!v || !v->h) return;
    EnableWindow(v->h,enabled);
    if (reasonN) tooltip(v,WIDE(reason));
}
void tape_control(int k,int tag,int x,int y,int w,int h,SLICE(label),SLICE(value)) {
    Form *f=&forms[current];
    if (f->count >= (int)ARRAYSIZE(f->items) || k<0 || k>=(int)ARRAYSIZE(fonts)) return;
    Widget *v=&f->items[f->count++];
    *v=(Widget){.kind=k,.tag=tag,.group=f->group,.hidden=f->hidden,.value=WIDE(value),
                .asked={px(x),px(y),px(x+w),px(y+h)}};
    anchor(tape_windows[current],v);
    if (k==21) v->value=lines(v->value,true);
    if (!v->value) v->value=_wcsdup(L"");
    if (k==13 || k==14 || k==17 || k==18 || k==29) return;
    WCHAR *s=WIDE(label);
    DWORD style=WS_CHILD | (v->hidden ? 0 : WS_VISIBLE), ex=0;
    const WCHAR *cls, *text=s;
    if (button(k)) {
        cls=L"BUTTON"; style|=BS_OWNERDRAW|WS_TABSTOP;
        v->checked=k==9 && v->value[0]==L'1';
    } else if (k==10 || k==11 || k==21 || k==32) {
        cls=L"EDIT"; text=v->value;
        x+=3; w-=6; y+=5; h-=10;
        style|=WS_TABSTOP|(k==32 ? ES_READONLY|ES_MULTILINE|ES_NOHIDESEL :
            k==21 ? ES_MULTILINE|ES_WANTRETURN|ES_AUTOVSCROLL|WS_VSCROLL : ES_AUTOHSCROLL);
        if (k==11) style|=ES_PASSWORD;
    } else if (k==12 || k==19) {
        cls=L"COMBOBOX"; text=L"";
        style|=WS_TABSTOP|WS_VSCROLL|CBS_DROPDOWN|CBS_AUTOHSCROLL;
        h+=200;
    } else if (k==30) {
        cls=TRACKBAR_CLASSW; style|=WS_TABSTOP|TBS_HORZ|TBS_NOTICKS|TBS_BOTH;
    } else if (k==34) {
        cls=PROGRESS_CLASSW;
    } else {
        cls=L"STATIC"; style|=SS_OWNERDRAW|SS_NOPREFIX;
    }
    v->h=CreateWindowExW(ex,cls,text,style,px(x),px(y),px(w),px(h),tape_windows[current],
        (HMENU)(INT_PTR)tag,GetModuleHandleW(NULL),NULL);
    SetWindowLongPtrW(v->h,GWLP_USERDATA,(LONG_PTR)v);
    SendMessageW(v->h,WM_SETFONT,(WPARAM)fonts[k],TRUE);
    if (k==33 && v->h) {
        command_name(v->h,s);
        SetWindowSubclass(v->h,copy_hover,1,(DWORD_PTR)v);
    }
    if (k==19) {
        COMBOBOXINFO info={.cbSize=sizeof(info)};
        if (GetComboBoxInfo(v->h,&info)) SendMessageW(info.hwndItem,EM_SETREADONLY,TRUE,0);
    }
    if (k==30) {
        SendMessageW(v->h,TBM_SETRANGEMAX,FALSE,10000);
        SendMessageW(v->h,TBM_SETPAGESIZE,0,500);
        SendMessageW(v->h,TBM_SETPOS,TRUE,_wtoi(v->value));
    }
    if (k==34 && v->h) {
        command_name(v->h,s);
        SetWindowSubclass(v->h,progress_proc,1,(DWORD_PTR)v);
        SendMessageW(v->h,PBM_SETRANGE32,0,10000);
        SendMessageW(v->h,PBM_SETPOS,_wtoi(v->value)*100,0);
    }
    if (k==12) SetWindowTextW(v->h,v->value);
    if (k==10 || k==11 || k==21 || k==32) {
        SendMessageW(v->h,EM_SETMARGINS,EC_LEFTMARGIN|EC_RIGHTMARGIN,MAKELPARAM(px(6),px(6)));
        if (k==32) command_name(v->h,s);
        else SendMessageW(v->h,EM_SETCUEBANNER,TRUE,(LPARAM)s);
        if (k==21) SendMessageW(v->h,EM_SETWORDBREAKPROC,0,(LPARAM)word_break);
    }
    anchor(tape_windows[current],v);
    tooltip(v,s);
}
void tape_wave(int tag,const uint8_t *levels,size_t count,bool silent) {
    Widget *v=lookup(tag);
    if (!v || !v->h || v->kind!=25 || count!=sizeof(v->levels)) return;
    if (silent==v->silent && !memcmp(v->levels,levels,count)) return;
    v->silent=silent;
    memcpy(v->levels,levels,count);
    InvalidateRect(v->h,NULL,FALSE);
}
void tape_set(int tag,SLICE(value),bool add) {
    Widget *v=lookup(tag);
    if (!v || (!v->h && v->kind!=29)) return;
    WCHAR *s=WIDE(value);
    if (!s) return;
    if (v->kind==29) {
        if (wcscmp(v->value,s)) {
            free(v->value);
            v->value=s;
            InvalidateRect(tape_windows[1],&v->rect,TRUE);
        } else free(s);
        return;
    }
    // Do not pull the knob from under the mouse.
    if (v->kind==30) { if (GetCapture()!=v->h) SendMessageW(v->h,TBM_SETPOS,TRUE,_wtoi(s)); free(s); return; }
    if (v->kind==34) { SendMessageW(v->h,PBM_SETPOS,_wtoi(s)*100,0); free(s); return; }
    if (add && (v->kind==12 || v->kind==19))
        SendMessageW(v->h,*s ? CB_ADDSTRING : CB_RESETCONTENT,0,(LPARAM)s);
    else if (v->kind==19) SendMessageW(v->h,CB_SETCURSEL,_wtoi(s),0);
    else if (v->kind==9) v->checked=(*s==L'1');
    else if (!add) {
        if (v->kind==21) s=lines(s,true);
        SetWindowTextW(v->h,s);
    }
    InvalidateRect(v->h,NULL,TRUE);
    free(s);
}
size_t choose_path(int tag,char *out,size_t cap);
bool tape_copy_text(SLICE(text),bool test) {
    if (!textN) return false;
    WCHAR *s=WIDE(text);
    if (!s) return false;
    SIZE_T bytes=(wcslen(s)+1)*sizeof(WCHAR);
    HGLOBAL data=GlobalAlloc(GHND,bytes);
    WCHAR *dst=data ? GlobalLock(data) : NULL;
    if (!dst) { if (data) GlobalFree(data); free(s); return false; }
    memcpy(dst,s,bytes);
    GlobalUnlock(data);
    bool ok=false;
    if (test) {
        const WCHAR *readback=GlobalLock(data);
        if (readback) {
            ok=!memcmp(readback,s,bytes);
            GlobalUnlock(data);
        }
    } else if (tape_windows[1] && OpenClipboard(tape_windows[1])) {
        ok=EmptyClipboard() && SetClipboardData(CF_UNICODETEXT,data)!=NULL;
        if (ok) data=NULL; // The clipboard owns it after successful transfer.
        CloseClipboard();
    }
    if (data) GlobalFree(data);
    free(s);
    return ok;
}
size_t tape_get(int tag,char *out,size_t cap) {
    if (tag<0) return choose_path(tag,out,cap);
    Widget *v=lookup(tag);
    if (!v || !v->h) return 0;
    if (v->kind==34) {
        WCHAR n[16];
        swprintf(n,16,L"%d",(int)SendMessageW(v->h,PBM_GETPOS,0,0)/100);
        return utf8(n,out,cap);
    }
    if (v->kind==9 || v->kind==19 || v->kind==30) {
        WCHAR n[16];
        swprintf(n,16,L"%d",v->kind==9 ? (int)v->checked : v->kind==30 ? (int)SendMessageW(v->h,TBM_GETPOS,0,0) : (int)SendMessageW(v->h,CB_GETCURSEL,0,0));
        return utf8(n,out,cap);
    }
    int len=GetWindowTextLengthW(v->h)+1;
    WCHAR *s=calloc(len,sizeof(WCHAR));
    if (!s) return 0;
    GetWindowTextW(v->h,s,len);
    if (v->kind==21 && !(s=lines(s,false))) return 0;
    size_t n=utf8(s,out,cap);
    if (v->kind==11) SecureZeroMemory(s,len*sizeof(WCHAR));
    free(s);
    return n;
}
void tape_choices(int tag,int first,SLICE(one),SLICE(two),bool testFirst) {
    Widget *v=lookup(tag);
    if (!v || !v->h) return;
    HMENU choices=CreatePopupMenu();
    WCHAR *a=WIDE(one), *b=WIDE(two);
    AppendMenuW(choices,MF_STRING,first,a); AppendMenuW(choices,MF_STRING,first+1,b);
    RECT r; GetWindowRect(v->h,&r);
    int id=testFirst ? GetMenuItemID(choices,0) :
        TrackPopupMenu(choices,TPM_RETURNCMD|TPM_RIGHTALIGN,r.right,r.bottom,0,tape_windows[1],NULL);
    if (id>0) post(id);
    DestroyMenu(choices); free(a); free(b);
}
void tape_focus(int tag,int yes,int no) {
    Widget *v=lookup(tag);
    if (!v) return;
    editor=v->h; submit=yes; cancel=no;
    SetFocus(editor);
    SendMessageW(editor,EM_SETSEL,0,-1);
}
bool tape_click(int tag) {
    if (tag==1) { SendMessageW(tape_windows[0],TRAY_MSG,1,WM_LBUTTONUP); return true; }
    Widget *v=lookup(tag);
    if (!v || !button(v->kind) || !displayed(v->h) || !IsWindowEnabled(v->h)) {
        if (smoke) fprintf(stderr,"Win32 control %d unavailable, kind=%d control=%lx parent=%lx enabled=%d\n",
            tag,v ? v->kind : -1,v ? GetWindowLongW(v->h,GWL_STYLE) : 0L,
            v ? GetWindowLongW(GetParent(v->h),GWL_STYLE) : 0L,v && IsWindowEnabled(v->h));
        return false;
    }
    SetActiveWindow(GetParent(v->h));
    int before=queued;
    SendMessageW(v->h,BM_CLICK,0,0);
    if (smoke && queued==before) fprintf(stderr,"Win32 BM_CLICK %d did not dispatch an action\n",tag);
    return queued>before;
}
bool tape_edit_command(bool ok) {
    return editor && displayed(editor) && tape_click(ok ? submit : cancel);
}
int tape_poll(int ms) {
    ULONGLONG until=GetTickCount64()+max(ms,0);
    while (!queued) {
        MSG m;
        while (!queued && PeekMessageW(&m,NULL,0,0,PM_REMOVE)) {
            // Leave Ctrl+C and the Copy context menu to the native EDIT.
            if (m.message==WM_KEYDOWN && m.wParam=='A' && GetKeyState(VK_CONTROL)<0 && m.hwnd) {
                Widget *v=lookup(GetDlgCtrlID(m.hwnd));
                if (v && v->kind==32 && v->h==m.hwnd) {
                    SendMessageW(m.hwnd,EM_SETSEL,0,-1);
                    continue;
                }
            }
            if (m.message==WM_KEYDOWN && m.hwnd==editor && (m.wParam==VK_RETURN || m.wParam==VK_ESCAPE)
                && tape_edit_command(m.wParam==VK_RETURN)) continue;
            if (m.message==WM_KEYDOWN && m.wParam==VK_ESCAPE && IsWindowVisible(tape_windows[0])) {
                ShowWindow(tape_windows[0],SW_HIDE); continue;
            }
            if (m.message==WM_KEYDOWN && m.wParam==VK_TAB) {
                HWND win=GetAncestor(m.hwnd,GA_ROOT);
                SetFocus(GetNextDlgTabItem(win,m.hwnd,GetKeyState(VK_SHIFT)<0)); continue;
            }
            TranslateMessage(&m); DispatchMessageW(&m);
        }
        ULONGLONG now=GetTickCount64();
        if (queued || now>=until) break;
        MsgWaitForMultipleObjectsEx(0,NULL,(DWORD)(until-now),QS_ALLINPUT,MWMO_INPUTAVAILABLE);
    }
    if (!queued) return 0;
    int tag=actions[0];
    memmove(actions,actions+1,(--queued)*sizeof(int));
    return tag;
}
