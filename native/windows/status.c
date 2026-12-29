// Rasterize the same Blood primitives for a square Windows tray slot.
// Pixels are premultiplied BGRA, with 4x sampling in both directions.
#include "host.h"
#include <wincodec.h>
#include <math.h>

enum { SCALE=4, MAX_SIDE=256 };
static uint32_t pixels[MAX_SIDE*MAX_SIDE], brush;
static int width, height;
static NOTIFYICONDATAW tray;

bool tray_attach(void) {
    tray.cbSize=sizeof(tray);
    tray.hWnd=tape_windows[0]; tray.uID=1; tray.uCallbackMessage=TRAY_MSG;
    tray.uFlags=NIF_MESSAGE|NIF_TIP|(tray.hIcon ? NIF_ICON : 0);
    if (!tray.szTip[0]) wcscpy(tray.szTip,L"Tape");
    return Shell_NotifyIconW(NIM_ADD,&tray) || Shell_NotifyIconW(NIM_MODIFY,&tray);
}
void tray_detach(void) {
    Shell_NotifyIconW(NIM_DELETE,&tray);
    if (tray.hIcon) DestroyIcon(tray.hIcon);
}
void tape_alert(SLICE(text)) {
    WCHAR *s=WIDE(text);
    if (!s) return;
    tray.uFlags=NIF_INFO;
    tray.dwInfoFlags=NIIF_INFO|NIIF_RESPECT_QUIET_TIME;
    wcscpy(tray.szInfoTitle,L"Tape");
    lstrcpynW(tray.szInfo,s,ARRAYSIZE(tray.szInfo));
    Shell_NotifyIconW(NIM_MODIFY,&tray);
    free(s);
}
bool tape_reduce(void) {
    BOOL animate=TRUE;
    return SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION,0,&animate,0) && !animate;
}
static uint32_t scaled(uint32_t color,int scale) {
    uint32_t value=0;
    for (int bit=0; bit<32; bit+=8)
        value |= ((((color>>bit)&255)*scale+127)/255)<<bit;
    return value;
}
void tape_ink(int color,double opacity) {
    unsigned alpha=(unsigned)(opacity*255+0.5);
    brush=(alpha<<24)|scaled(color&0xffffff,alpha);
}
void tape_canvas(double w,double h,int color) {
    width=min((int)(w*SCALE),MAX_SIDE);
    height=min((int)(h*SCALE),MAX_SIDE);
    memset(pixels,0,sizeof(pixels));
    tape_ink(color,1);
}
static double clamp(double x,double a,double b) { return x<a ? a : x>b ? b : x; }
void tape_draw(int op,double x,double y,double w,double h,double r) {
    bool line=op==2 || op==3;
    double vx=w-x, vy=h-y, length=vx*vx+vy*vy;
    if (line) r/=2;
    for (int j=0; j<height; ++j) {
        double py=(height-j-0.5)/SCALE;
        for (int i=0; i<width; ++i) {
            double px=(i+0.5)/SCALE, dx, dy;
            if (line) {
                double t=length ? clamp(((px-x)*vx+(py-y)*vy)/length,0,1) : 0;
                dx=px-x-vx*t; dy=py-y-vy*t;
            } else {
                if (px<x || px>x+w || py<y || py>y+h) continue;
                dx=px-clamp(px,x+r,x+w-r); dy=py-clamp(py,y+r,y+h-r);
            }
            if (dx*dx+dy*dy > r*r) continue;
            uint32_t *p=&pixels[j*width+i];
            *p=(op&1) ? 0 : brush + scaled(*p,255-(brush>>24));
        }
    }
}
static HBITMAP surface(int w,int h,uint32_t **data) {
    BITMAPINFO b={.bmiHeader={.biSize=sizeof(BITMAPINFOHEADER),.biWidth=w,.biHeight=-h,
        .biPlanes=1,.biBitCount=32,.biCompression=BI_RGB}};
    return CreateDIBSection(NULL,&b,DIB_RGB_COLORS,(void **)data,NULL,0);
}
void tape_present(SLICE(timer),SLICE(tip)) {
    // The full timer is part of Blood's localized tooltip and menu status.
    (void)timer; (void)timerN;
    if (!width || !height) return;
    int side=max(32,GetSystemMetrics(SM_CXSMICON));
    uint32_t *image=NULL;
    HBITMAP color=surface(side,side,&image);
    if (!color) return;
    for (int y=0; y<side; ++y) for (int x=0; x<side; ++x) {
        unsigned a=0, b=0;
        for (int v=0; v<4; ++v) for (int u=0; u<4; ++u) {
            int i=((x*4+u)*width)/(side*4);
            int j=((y*4+v)*width)/(side*4)-(width-height)/2;
            uint32_t p=(j>=0 && j<height) ? pixels[j*width+i] : 0;
            a+=p&0x00ff00ff; b+=(p>>8)&0x00ff00ff;
        }
        image[y*side+x]=((a>>4)&0x00ff00ff)|(((b>>4)&0x00ff00ff)<<8);
    }
    HBITMAP mask=CreateBitmap(side,side,1,1,NULL);
    ICONINFO info={.fIcon=TRUE,.hbmMask=mask,.hbmColor=color};
    HICON icon=CreateIconIndirect(&info);
    DeleteObject(mask); DeleteObject(color);
    if (!icon) return;
    if (tray.hIcon) DestroyIcon(tray.hIcon);
    tray.hIcon=icon;
    WCHAR *s=WIDE(tip);
    if (s) lstrcpynW(tray.szTip,s,ARRAYSIZE(tray.szTip));
    free(s);
    tray.uFlags=NIF_ICON|NIF_TIP;
    Shell_NotifyIconW(NIM_MODIFY,&tray);
}

// WIC to a caller-owned buffer. WM_PRINT asks only our own HWND to render.
static size_t png(uint32_t *data,int w,int h,char *out,size_t cap) {
    IWICImagingFactory *factory=NULL;
    IWICStream *stream=NULL;
    IWICBitmapEncoder *encoder=NULL;
    IWICBitmapFrameEncode *frame=NULL;
    WICPixelFormatGUID fmt=GUID_WICPixelFormat32bppBGRA;
    ULARGE_INTEGER end={0};
    for (int i=0; i<w*h; i++) {
        unsigned a=data[i]>>24;
        if (a && a<255) data[i]=(a<<24)|(scaled(data[i]&0xffffff,255*255/a)&0xffffff);
    }
    if (SUCCEEDED(CoCreateInstance(&CLSID_WICImagingFactory,NULL,CLSCTX_INPROC_SERVER,&IID_IWICImagingFactory,(void **)&factory))
        && SUCCEEDED(IWICImagingFactory_CreateStream(factory,&stream))
        && SUCCEEDED(IWICStream_InitializeFromMemory(stream,(BYTE *)out,(DWORD)cap))
        && SUCCEEDED(IWICImagingFactory_CreateEncoder(factory,&GUID_ContainerFormatPng,NULL,&encoder))
        && SUCCEEDED(IWICBitmapEncoder_Initialize(encoder,(IStream *)stream,WICBitmapEncoderNoCache))
        && SUCCEEDED(IWICBitmapEncoder_CreateNewFrame(encoder,&frame,NULL))
        && SUCCEEDED(IWICBitmapFrameEncode_Initialize(frame,NULL))
        && SUCCEEDED(IWICBitmapFrameEncode_SetSize(frame,w,h))
        && SUCCEEDED(IWICBitmapFrameEncode_SetPixelFormat(frame,&fmt))
        && IsEqualGUID(&fmt,&GUID_WICPixelFormat32bppBGRA)
        && SUCCEEDED(IWICBitmapFrameEncode_WritePixels(frame,h,4*w,4*w*h,(BYTE *)data))
        && SUCCEEDED(IWICBitmapFrameEncode_Commit(frame)) && SUCCEEDED(IWICBitmapEncoder_Commit(encoder))) {
        LARGE_INTEGER zero={0};
        IWICStream_Seek(stream,zero,STREAM_SEEK_CUR,&end);
    }
    if (frame) IWICBitmapFrameEncode_Release(frame);
    if (encoder) IWICBitmapEncoder_Release(encoder);
    if (stream) IWICStream_Release(stream);
    if (factory) IWICImagingFactory_Release(factory);
    return end.QuadPart<=cap ? end.QuadPart : 0;
}
size_t tape_snapshot(int which,char *out,size_t cap) {
    HWND win=tape_windows[which!=0];
    RECT rect;
    if (which==3) GetWindowRect(win,&rect); else GetClientRect(win,&rect);
    int w=rect.right-rect.left, h=rect.bottom-rect.top;
    if (which==2) { w=width; h=height; }
    if (which==4) { w=58*6*SCALE; h=28*SCALE; }
    if (w<=0 || h<=0) return 0;
    uint32_t *data=NULL;
    HBITMAP bitmap=surface(w,h,&data);
    if (!bitmap) return 0;
    if (which==2) memcpy(data,pixels,width*height*sizeof(*data));
    else if (which==4) {
        const uint32_t colors[]={0x8bc5ef,0x457db9,0x075be6,0xe1ecf5,0x202129,0x888888};
        int span=w/6;
        for (int y=0; y<h; y++) for (int x=0; x<w; x++) {
            int i=x%span-(span-width)/2, j=y-(h-height)/2;
            uint32_t p=(i>=0 && i<width && j>=0 && j<height) ? pixels[j*width+i] : 0;
            data[y*w+x]=p+scaled(colors[x/span]|0xff000000,255-(p>>24));
        }
    } else {
        HDC dc=CreateCompatibleDC(NULL);
        HGDIOBJ old=SelectObject(dc,bitmap);
        // DefWindowProc offsets PRF_CHILDREN by the caption and frame even
        // for PRF_CLIENT alone. Use each child HWND's real client position.
        POINT base={0};
        if (which==3) {
            SendMessageW(win,WM_PRINT,(WPARAM)dc,PRF_NONCLIENT);
            ClientToScreen(win,&base);
            base.x-=rect.left; base.y-=rect.top;
        }
        SetViewportOrgEx(dc,base.x,base.y,NULL);
        SendMessageW(win,WM_PRINTCLIENT,(WPARAM)dc,PRF_CLIENT|PRF_ERASEBKGND);
        for (HWND child=GetWindow(win,GW_CHILD); child; child=GetWindow(child,GW_HWNDNEXT)) {
            if (!(GetWindowLongW(child,GWL_STYLE)&WS_VISIBLE)) continue;
            RECT r;
            GetWindowRect(child,&r);
            MapWindowPoints(NULL,win,(POINT *)&r,2);
            int cw=r.right-r.left,ch=r.bottom-r.top;
            HDC part=CreateCompatibleDC(dc);
            HBITMAP buffer=CreateCompatibleBitmap(dc,cw,ch);
            HGDIOBJ prev=SelectObject(part,buffer);
            BitBlt(part,0,0,cw,ch,dc,r.left,r.top,SRCCOPY);
            RedrawWindow(child,NULL,NULL,RDW_INVALIDATE|RDW_ERASE|RDW_ALLCHILDREN);
            SendMessageW(child,WM_PRINT,(WPARAM)part,PRF_CLIENT|PRF_NONCLIENT|PRF_ERASEBKGND|PRF_CHILDREN);
            BitBlt(dc,r.left,r.top,cw,ch,part,0,0,SRCCOPY);
            SelectObject(part,prev); DeleteObject(buffer); DeleteDC(part);
        }
        SelectObject(dc,old); DeleteDC(dc);
        GdiFlush();
        for (int i=0; i<w*h; i++) data[i]|=0xff000000;
    }
    size_t n=png(data,w,h,out,cap);
    DeleteObject(bitmap);
    return n;
}
