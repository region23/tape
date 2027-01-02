// GTK 3 host for the Desktop ABI. Blood supplies the layout, localized text,
// action IDs, capture state, clock and drawing commands on all platforms.
#include "host.h"
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

typedef struct {
    GtkWidget *widget, *entry;
    int tag, kind, group, x, y, w, h;
    bool list, below, stretch, dragging;
    uint8_t levels[22];
    bool silent, blue;
    int32_t cuts[5];
    int count, value;
} Control;
typedef struct {
    GtkWidget *window, *layout, *rows, *scroll;
    GPtrArray *items;
    int w, h, dx, dy, group, scroll_tag;
    double offset;
    bool hidden, below;
} Form;

static Form forms[2], *current;
static int editor, submit, cancel;
static GQueue actions = G_QUEUE_INIT;
static GtkWidget *cassette, *elapsed;
static GtkStatusIcon *tray;
static cairo_t *canvas;
static bool updating, demo;

GtkWindow *tape_owner(void) {
    for (int i=1; i>=0; --i)
        if (forms[i].window && gtk_window_is_active(GTK_WINDOW(forms[i].window))) return GTK_WINDOW(forms[i].window);
    for (int i=1; i>=0; --i)
        if (forms[i].window && gtk_widget_get_visible(forms[i].window)) return GTK_WINDOW(forms[i].window);
    return NULL;
}
static void post(int tag) {
    if (tag && !updating && actions.length<64) g_queue_push_tail(&actions,GINT_TO_POINTER(tag));
}
static void action(gpointer sender, gpointer data) {
    (void)sender;
    post(GPOINTER_TO_INT(data));
}
static gboolean timeout(gpointer expired) {
    *(bool *)expired=true;
    return G_SOURCE_REMOVE;
}
static bool has_tray(void);
int tape_poll(int ms) {
    if (!actions.length && ms>0) {
        bool expired=false;
        guint source=g_timeout_add(ms,timeout,&expired);
        while (!actions.length && !expired) g_main_context_iteration(NULL,TRUE);
        if (!expired) g_source_remove(source);
    } else if (!actions.length) g_main_context_iteration(NULL,FALSE);
    // Not all XEmbed managers send a final notification when they exit.
    // Ask Blood to rebuild the menu if the hidden window has lost its tray.
    if (!actions.length && !demo && forms[0].w && !gtk_widget_get_visible(forms[0].window) && !has_tray()) return 1;
    return GPOINTER_TO_INT(g_queue_pop_head(&actions));
}

// GtkStatusIcon implements the XEmbed protocol only. Keep the menu in a
// normal task-switcher window on Wayland or when there is no tray manager.
G_GNUC_BEGIN_IGNORE_DEPRECATIONS
static bool has_tray(void) { return tray && gtk_status_icon_is_embedded(tray); }
static void tray_menu(GtkStatusIcon *icon, guint button, guint time, gpointer data) {
    (void)icon; (void)button; (void)time; (void)data;
    post(1);
}
static void init_tray(void) {
#ifdef GDK_WINDOWING_X11
    if (!GDK_IS_X11_DISPLAY(gdk_display_get_default())) return;
    tray=gtk_status_icon_new();
    gtk_status_icon_set_title(tray,"Tape");
    g_signal_connect(tray,"activate",G_CALLBACK(action),GINT_TO_POINTER(1));
    g_signal_connect(tray,"popup-menu",G_CALLBACK(tray_menu),NULL);
    gtk_status_icon_set_visible(tray,TRUE);
#endif
}
void tape_present(SLICE(timer), SLICE(tip)) {
    if (!canvas || !cassette) return;
    cairo_surface_t *surface=cairo_get_target(canvas);
    int w=cairo_image_surface_get_width(surface), h=cairo_image_surface_get_height(surface);
    GdkPixbuf *pix=gdk_pixbuf_get_from_surface(surface,0,0,w,h);
    GdkPixbuf *small=gdk_pixbuf_scale_simple(pix,w/3,h/3,GDK_INTERP_BILINEAR);
    g_autofree char *status=tape_string(tip,tipN);
    g_autofree char *text=tape_string(timer,timerN);
    gtk_image_set_from_pixbuf(GTK_IMAGE(cassette),small);
    gtk_label_set_text(GTK_LABEL(elapsed),text);
    gtk_widget_set_tooltip_text(cassette,status);
    gtk_window_set_title(GTK_WINDOW(forms[0].window),status);
    if (tray) {
        gtk_status_icon_set_from_pixbuf(tray,pix);
        gtk_status_icon_set_tooltip_text(tray,status);
    }
    g_object_unref(small);
    g_object_unref(pix);
}
G_GNUC_END_IGNORE_DEPRECATIONS

bool tape_reduce(void) {
    gboolean animations=TRUE;
    g_object_get(gtk_settings_get_default(),"gtk-enable-animations",&animations,NULL);
    return !animations;
}
static void ink(cairo_t *cr, int rgb, double alpha) {
    cairo_set_source_rgba(cr,(rgb>>16&255)/255.,(rgb>>8&255)/255.,(rgb&255)/255.,alpha);
}
static void rounded(cairo_t *cr, double x, double y, double w, double h, double r) {
    cairo_new_sub_path(cr);
    cairo_arc(cr,x+w-r,y+r,r,-G_PI_2,0);
    cairo_arc(cr,x+w-r,y+h-r,r,0,G_PI_2);
    cairo_arc(cr,x+r,y+h-r,r,G_PI_2,G_PI);
    cairo_arc(cr,x+r,y+r,r,G_PI,3*G_PI_2);
    cairo_close_path(cr);
}
void tape_ink(int color, double alpha) { ink(canvas,color,alpha); }
void tape_canvas(double w, double h, int color) {
    if (canvas) cairo_destroy(canvas);
    cairo_surface_t *surface=cairo_image_surface_create(CAIRO_FORMAT_ARGB32,4*w,4*h);
    canvas=cairo_create(surface);
    cairo_surface_destroy(surface);
    // AppKit-compatible points, measured from the bottom of the cassette.
    cairo_translate(canvas,0,4*h);
    cairo_scale(canvas,4,-4);
    cairo_set_line_cap(canvas,CAIRO_LINE_CAP_ROUND);
    tape_ink(color,1);
}
void tape_draw(int op, double x, double y, double w, double h, double r) {
    cairo_set_operator(canvas,(op&1) ? CAIRO_OPERATOR_CLEAR : CAIRO_OPERATOR_OVER);
    if (op>=2) {
        cairo_set_line_width(canvas,r);
        cairo_move_to(canvas,x,y);
        cairo_line_to(canvas,w,h);
        cairo_stroke(canvas);
    } else {
        rounded(canvas,x,y,w,h,r);
        cairo_fill(canvas);
    }
}

static Control *find(int tag) {
    if (tag) for (int i=1; i>=0; --i) {
        GPtrArray *items=forms[i].items;
        if (!items) continue;
        for (guint j=0; j<items->len; ++j) {
            Control *c=items->pdata[j];
            if (c->tag==tag) return c;
        }
    }
    return NULL;
}
static void style(GtkWidget *widget, const char *name) {
    gtk_style_context_add_class(gtk_widget_get_style_context(widget),name);
}
static void describe(GtkWidget *widget, const char *label) {
    atk_object_set_name(gtk_widget_get_accessible(widget),label);
    gtk_widget_set_tooltip_text(widget,label);
}
static gboolean close_window(GtkWidget *window, GdkEvent *event, gpointer data) {
    (void)event; (void)data;
    if (window==forms[0].window && !has_tray()) post(-1);
    else gtk_widget_hide(window);
    return TRUE;
}
bool tape_click(int tag) {
    if (tag==1) {
        if (tray) g_signal_emit_by_name(tray,"activate");
        else post(1);
        return true;
    }
    Control *c=find(tag);
    if (!c || !gtk_widget_is_visible(c->widget) || !gtk_widget_is_sensitive(c->widget)) return false;
    guint before=actions.length;
    if (GTK_IS_BUTTON(c->widget)) gtk_button_clicked(GTK_BUTTON(c->widget));
    else if (GTK_IS_SWITCH(c->widget)) {
        GtkSwitch *sw=GTK_SWITCH(c->widget);
        gtk_switch_set_active(sw,!gtk_switch_get_active(sw));
    }
    return actions.length>before;
}
bool tape_edit_command(bool ok) {
    Control *c=find(editor);
    return c && gtk_widget_is_visible(c->widget) && tape_click(ok ? submit : cancel);
}
static gboolean key(GtkWidget *window, GdkEventKey *event, gpointer data) {
    (void)data;
    Control *c=find(editor);
    if (c && c->entry && gtk_window_get_focus(GTK_WINDOW(window))==c->entry) {
        if (event->keyval==GDK_KEY_Return || event->keyval==GDK_KEY_KP_Enter) return tape_edit_command(true);
        if (event->keyval==GDK_KEY_Escape && tape_edit_command(false)) return TRUE;
    }
    if (event->keyval!=GDK_KEY_Escape || (window==forms[0].window && !has_tray())) return FALSE;
    gtk_widget_hide(window);
    return TRUE;
}

// Keep the sidebar fixed, extend long fields and anchor the right column.
// Coordinates within scrolling lists are relative to the list's own layout.
static void place(Form *f, Control *c) {
    int x=c->x,y=c->y,w=c->w,h=c->h;
    if (f==&forms[1]) {
        int left=x+(c->list ? 238 : 0);
        if (left<212) {
            if (h>=f->h) h+=f->dy;
            else if (y>=450 || (c->tag>=160 && c->tag<=165)) y+=f->dy;
        } else {
            if (w>=(GTK_IS_BUTTON(c->widget) ? 400 : 170)) w+=f->dx;
            else if (left>=440) x+=f->dx;
            if (c->stretch || c->kind==21 || (c->kind==29 && h>100)) h+=f->dy;
            if (c->below || c->tag==102 || c->tag==38) y+=f->dy;
        }
    }
    gtk_widget_set_size_request(c->widget,w,h);
    GtkLayout *parent=GTK_LAYOUT(c->list ? f->rows : f->layout);
    if (gtk_widget_get_parent(c->widget)) gtk_layout_move(parent,c->widget,x,y);
    else gtk_layout_put(parent,c->widget,x,y);
}
static gboolean relayout(gpointer data) {
    gtk_widget_queue_allocate(GTK_WIDGET(data));
    return G_SOURCE_REMOVE;
}
static void allocate(GtkWidget *widget, GtkAllocation *size, gpointer data) {
    Form *f=data;
    int dx=MAX(0,size->width-f->w),dy=MAX(0,size->height-f->h);
    if (dx==f->dx && dy==f->dy) return;
    f->dx=dx; f->dy=dy;
    for (guint i=0; i<f->items->len; ++i) place(f,f->items->pdata[i]);
    // GTK has already allocated the children for this frame.
    g_idle_add(relayout,widget);
}
static const char css[]=
    ".tape {font-size:13px; background-color:@theme_base_color; color:@theme_fg_color}"
    ".tape .small {font-size:12px; opacity:.72}"
    ".tape .section {font-size:16px; font-weight:600}"
    ".tape .title {font-size:24px; font-weight:bold}"
    ".tape .brand {font-size:20px; font-weight:bold}"
    ".tape .status {font-size:14px; font-weight:600}"
    ".tape .sidebar {background-color:alpha(@theme_fg_color,.055)}"
    ".tape .rule {background-color:alpha(@theme_fg_color,.15)}"
    ".tape .card {border:1px solid alpha(@theme_fg_color,.19); border-radius:9px}"
    ".tape .badge {border-radius:50%; color:white}"
    ".tape .badge.blue {background-color:#075be6} .tape .card.blue {border-color:#075be6}"
    ".tape .badge.red {background-color:#ee1428} .tape .badge.gray {background-color:#939597}"
    ".tape .badge.orange {background-color:#da6300} .tape .card.orange {border-color:#da6300}"
    ".tape .badge.green, .tape .badge.ready {background-color:#1b7a3d} .tape .card.green {border-color:#1b7a3d}"
    ".tape button {padding:0 6px; min-height:0; min-width:0; border-radius:7px; box-shadow:none}"
    ".tape button.flat {padding:0}"
    ".tape button.nav {padding:0 9px}"
    ".tape button.suggested-action {background-image:none; background-color:#087cef; color:white; border-color:transparent}"
    ".tape button.destructive-action {background-image:none; background-color:#e51a35; color:white; border-color:transparent}"
    ".tape button.suggested-action:hover, .tape button.destructive-action:hover {opacity:.85}"
    ".tape button.round {border-radius:50%; padding:0}"
    ".tape button:disabled {opacity:.58}"
    ".tape .done {color:#208f46} .tape .link {color:@theme_selected_bg_color}"
    ".tape .dim {opacity:.64} .tape .todo {opacity:.44}"
    ".tape entry {min-height:0; min-width:0; padding:0 7px}"
    ".tape entry.command {font-family:monospace; padding-right:43px}"
    ".tape switch, .tape switch slider {min-height:18px; min-width:18px}"
    ".tape scale {min-height:0; padding:0 8px} .tape scale slider {min-width:14px; min-height:14px}";
int tape_start(void) {
    if (forms[0].window) return 1;
    const char *flatpak=g_getenv("FLATPAK_ID");
    bool sandbox=g_strcmp0(flatpak,"io.github.region23.Tape")==0;
    if (sandbox) g_set_prgname(flatpak);
    g_set_application_name("Tape");
    if (!gtk_init_check(NULL,NULL)) {
        g_printerr("%s\n",tape_english ? "Tape needs a graphical desktop." : "Для запуска Tape нужна графическая среда.");
        return 0;
    }
    demo=tape_demo();
    gtk_window_set_default_icon_name(sandbox ? flatpak : "local.tape.recorder");
    GtkCssProvider *provider=gtk_css_provider_new();
    gtk_css_provider_load_from_data(provider,css,-1,NULL);
    gtk_style_context_add_provider_for_screen(gdk_screen_get_default(),GTK_STYLE_PROVIDER(provider),
                                              GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    g_object_unref(provider);
    for (int i=0; i<2; ++i) {
        Form *f=&forms[i];
        f->items=g_ptr_array_new_with_free_func(g_free);
        f->window=gtk_window_new(GTK_WINDOW_TOPLEVEL);
        gtk_window_set_resizable(GTK_WINDOW(f->window),i==1);
        gtk_window_set_title(GTK_WINDOW(f->window),"Tape");
        f->layout=gtk_layout_new(NULL,NULL);
        style(f->layout,"tape");
        gtk_container_add(GTK_CONTAINER(f->window),f->layout);
        gtk_widget_show(f->layout);
        g_signal_connect(f->window,"delete-event",G_CALLBACK(close_window),NULL);
        g_signal_connect(f->window,"key-press-event",G_CALLBACK(key),NULL);
        if (i) g_signal_connect(f->layout,"size-allocate",G_CALLBACK(allocate),f);
    }
    // A visible cassette is also needed on desktops without an icon area.
    GtkWidget *bar=gtk_header_bar_new(), *title=gtk_box_new(GTK_ORIENTATION_HORIZONTAL,4);
    cassette=gtk_image_new();
    elapsed=gtk_label_new("");
    gtk_container_add(GTK_CONTAINER(title),cassette);
    gtk_container_add(GTK_CONTAINER(title),elapsed);
    gtk_header_bar_set_show_close_button(GTK_HEADER_BAR(bar),TRUE);
    gtk_header_bar_set_custom_title(GTK_HEADER_BAR(bar),title);
    gtk_window_set_titlebar(GTK_WINDOW(forms[0].window),bar);
    gtk_widget_show_all(bar);
    init_tray();
    return 1;
}
void tape_appearance(bool dark) {
    // Only the screenshot harness requests explicit light and dark variants.
    // Some themes (including Ubuntu's Yaru) publish these under separate names.
    if (demo) g_object_set(gtk_settings_get_default(),"gtk-theme-name","Adwaita",
                           "gtk-application-prefer-dark-theme",dark,NULL);
}
void tape_view(int window, int w, int h, SLICE(title)) {
    Form *f=current=&forms[window];
    if (window) {
        editor=0;
        if (f->scroll) f->offset=gtk_adjustment_get_value(gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(f->scroll)));
        else f->offset=0;
        g_autofree char *text=tape_string(title,titleN);
        gtk_window_set_title(GTK_WINDOW(f->window),text);
    }
    updating=true;
    for (guint i=0; i<f->items->len; ++i) {
        Control *c=f->items->pdata[i];
        if (!c->list) gtk_widget_destroy(c->widget);
    }
    g_ptr_array_set_size(f->items,0);
    updating=false;
    f->group=0; f->rows=f->scroll=NULL; f->hidden=f->below=false;
    if (f->w!=w || f->h!=h) {
        f->w=w; f->h=h;
        gtk_widget_set_size_request(f->layout,w,h);
        gtk_window_resize(GTK_WINDOW(f->window),w,h);
    }
}
void tape_show(int window) {
    if (window==-2) { gtk_widget_hide(forms[1].window); return; }
    if (window!=0 && (demo || has_tray())) gtk_widget_hide(forms[0].window);
    if (window<0) return;
    GtkWidget *win=forms[window].window;
    if (window || !gtk_widget_get_visible(win)) gtk_window_present(GTK_WINDOW(win));
}
bool tape_visible(int window) { return gtk_widget_get_visible(forms[window].window); }
void tape_resize(int w, int h) { gtk_window_resize(GTK_WINDOW(forms[1].window),w,h); }
void tape_group(int tag, bool hidden) {
    current=&forms[1];
    if (current->rows) current->below=true;
    current->group=tag;
    current->hidden=hidden;
}
static Control *attach(GtkWidget *widget, int kind, int tag, int x, int y, int w, int h) {
    Control *c=g_new0(Control,1);
    *c=(Control){.widget=widget,.tag=tag,.kind=kind,.group=current->group,.x=x,.y=y,.w=w,.h=h,
                 .list=current->rows && !current->below,.below=current->below};
    g_ptr_array_add(current->items,c);
    place(current,c);
    gtk_widget_show_all(widget);
    gtk_widget_set_visible(widget,!current->hidden);
    return c;
}
void tape_scroll(int tag, int x, int y, int w, int h, int content) {
    Form *f=current;
    for (guint i=0; i<f->items->len; ++i) {
        Control *c=f->items->pdata[i];
        if (c->kind==18 && c->x<=x && c->y<=y && c->x+c->w>=x+w && c->y+c->h>=y+h) {
            c->stretch=true;
            place(f,c);
        }
    }
    f->scroll=gtk_scrolled_window_new(NULL,NULL);
    gtk_scrolled_window_set_policy(GTK_SCROLLED_WINDOW(f->scroll),GTK_POLICY_NEVER,GTK_POLICY_AUTOMATIC);
    Control *list=attach(f->scroll,-1,tag,x,y,w,h);
    list->stretch=true;
    place(f,list);
    f->rows=gtk_layout_new(NULL,NULL);
    gtk_layout_set_size(GTK_LAYOUT(f->rows),1,content);
    gtk_container_add(GTK_CONTAINER(f->scroll),f->rows);
    gtk_widget_show(f->rows);
    GtkAdjustment *adj=gtk_scrolled_window_get_vadjustment(GTK_SCROLLED_WINDOW(f->scroll));
    gtk_container_set_focus_vadjustment(GTK_CONTAINER(f->rows),adj);
    if (tag==f->scroll_tag) gtk_adjustment_set_value(adj,f->offset);
    f->scroll_tag=tag;
}
void tape_hide(int tag, bool hidden) {
    for (guint i=0; i<forms[1].items->len; ++i) {
        Control *c=forms[1].items->pdata[i];
        if (c->tag==tag || c->group==tag) gtk_widget_set_visible(c->widget,!hidden);
    }
}
void tape_enable(int tag, bool enabled, SLICE(reason)) {
    Control *c=find(tag);
    if (!c) return;
    gtk_widget_set_sensitive(c->widget,enabled);
    if (reasonN) {
        g_autofree char *text=tape_string(reason,reasonN);
        gtk_widget_set_tooltip_text(c->widget,text);
    }
}
void tape_focus(int tag, int yes, int no) {
    Control *c=find(tag);
    if (!c || !c->entry) return;
    editor=tag; submit=yes; cancel=no;
    gtk_widget_grab_focus(c->entry);
    gtk_editable_select_region(GTK_EDITABLE(c->entry),0,-1);
}
void tape_choices(int tag, int first, SLICE(one), SLICE(two), bool test_first) {
    Control *c=find(tag);
    if (!c) return;
    GtkWidget *menu=gtk_menu_new();
    g_autofree char *a=tape_string(one,oneN), *b=tape_string(two,twoN);
    for (int i=0; i<2; ++i) {
        GtkWidget *item=gtk_menu_item_new_with_label(i ? b : a);
        g_signal_connect(item,"activate",G_CALLBACK(action),GINT_TO_POINTER(first+i));
        gtk_menu_shell_append(GTK_MENU_SHELL(menu),item);
    }
    gtk_widget_show_all(menu);
    if (test_first) {
        gtk_menu_shell_activate_item(GTK_MENU_SHELL(menu),gtk_menu_get_active(GTK_MENU(menu)),TRUE);
        gtk_widget_destroy(menu);
    } else {
        g_signal_connect(menu,"selection-done",G_CALLBACK(gtk_widget_destroy),NULL);
        gtk_menu_popup_at_widget(GTK_MENU(menu),c->widget,GDK_GRAVITY_SOUTH_EAST,GDK_GRAVITY_NORTH_EAST,NULL);
    }
}

static const char *symbol(const char *name) {
    static const struct { const char *key,*icon; } names[]={
        {"plus","list-add"},{"trash","user-trash"},{"pencil","document-edit"},
        {"folder.badge.plus","folder-new"},{"person.crop.circle","avatar-default"},
        {"play.fill","media-playback-start"},{"pause.fill","media-playback-pause"},
        {"stop.fill","media-playback-stop"},{"circle.fill","media-record"},
        {"mic","audio-input-microphone"},{"speaker.wave.2","audio-volume-high"},
        {"waveform","audio-x-generic"},{"gearshape","emblem-system"},{"folder","folder"},
        {"square.and.arrow.down","document-open"},{"globe","web-browser"},
        {"arrow.clockwise","view-refresh"},{"arrow.counterclockwise","edit-undo"},
        {"power","system-shutdown"},{"checkmark.shield","security-high"},{"person.2","system-users"},
        {"sparkles","star-new"},{"macwindow","window-new"},{"calendar","x-office-calendar"},
        {"chevron.left","go-previous"},{"chevron.right","go-next"},{"xmark","window-close"},
        {"xmark.circle","process-stop"},{"checkmark","emblem-ok"},{"checkmark.circle","emblem-ok"},
        {"checkmark.circle.fill","emblem-ok"},{"arrow.up.forward.square","go-jump"},
        {"slider.horizontal.3","preferences-system"},{"doc.text","text-x-generic"},
        {"doc.on.doc","edit-copy"},{"list.clipboard","edit-paste"},{"list.bullet.rectangle","view-list-bullet"},
        {"info.circle","help-about"},{"paperplane","mail-send"},{"exclamationmark","dialog-warning"},
        {"chevron.left.forwardslash.chevron.right","utilities-terminal"}
    };
    for (guint i=0; i<G_N_ELEMENTS(names); ++i) if (!strcmp(name,names[i].key)) return names[i].icon;
    return "dialog-information";
}
static void set_glyph(GtkWidget *image, const char *glyph) {
    g_autofree char *icon=g_strconcat(symbol(glyph),"-symbolic",NULL);
    gtk_image_set_from_icon_name(GTK_IMAGE(image),icon,GTK_ICON_SIZE_MENU);
}
static GtkWidget *caption(const char *s, int h) {
    GtkWidget *label=gtk_label_new(s);
    gtk_label_set_xalign(GTK_LABEL(label),0);
    gtk_label_set_ellipsize(GTK_LABEL(label),PANGO_ELLIPSIZE_END);
    gtk_label_set_max_width_chars(GTK_LABEL(label),1);
    if (h>34) {
        gtk_label_set_line_wrap(GTK_LABEL(label),TRUE);
        gtk_label_set_line_wrap_mode(GTK_LABEL(label),PANGO_WRAP_WORD_CHAR);
        gtk_label_set_lines(GTK_LABEL(label),MAX(2,h/16));
    }
    return label;
}
static GtkWidget *button(int kind, int tag, const char *s, const char *glyph) {
    GtkWidget *b=gtk_button_new(), *box=gtk_box_new(GTK_ORIENTATION_HORIZONTAL,8);
    bool row=kind==7 || kind==8, link=kind==31;
    if (kind!=4 && kind!=5 && kind!=6 && kind!=8 && kind!=24) style(b,"flat");
    if (kind==6 || kind==8 || kind==24) style(b,"suggested-action");
    if (kind==5) style(b,"destructive-action");
    if (kind==24) style(b,"round");
    if (kind==26) style(b,"done");
    if (kind==27) style(b,"todo");
    if (kind==28) style(b,"link");
    if (row) style(b,"nav");
    if (link) style(b,*glyph ? "dim" : "link");
    if (!row && !link && *glyph) gtk_widget_set_halign(box,GTK_ALIGN_CENTER);
    if (*glyph && !link) {
        GtkWidget *image=gtk_image_new();
        set_glyph(image,glyph);
        gtk_container_add(GTK_CONTAINER(box),image);
        g_object_set_data(G_OBJECT(b),"glyph",image);
    }
    if (kind<=8 || link) {
        GtkWidget *label=caption(s,0);
        if (!row && !link) {
            gtk_label_set_xalign(GTK_LABEL(label),.5);
            if (*glyph) gtk_label_set_max_width_chars(GTK_LABEL(label),-1);
        }
        gtk_box_pack_start(GTK_BOX(box),label,TRUE,TRUE,0);
    }
    gtk_container_add(GTK_CONTAINER(b),box);
    g_signal_connect(b,"clicked",G_CALLBACK(action),GINT_TO_POINTER(tag));
    return b;
}
static void mark(GtkWidget *widget, const char *value) {
    const char *space=strchr(value,' ');
    const char *classes[]={"blue","green","orange","red","ready","gray"};
    GtkStyleContext *ctx=gtk_widget_get_style_context(widget);
    const char *color="gray";
    for (guint i=0; i<G_N_ELEMENTS(classes); ++i) {
        gtk_style_context_remove_class(ctx,classes[i]);
        if (g_str_has_prefix(value,classes[i])) color=classes[i];
    }
    style(widget,color);
    if (space) set_glyph(widget,space+1);
}
static gboolean wave(GtkWidget *widget, cairo_t *cr, gpointer data) {
    Control *c=data;
    int mid=gtk_widget_get_allocated_height(widget)/2;
    if (c->silent) {
        ink(cr,0xee1428,1);
        cairo_rectangle(cr,0,mid-1,gtk_widget_get_allocated_width(widget),2);
        cairo_fill(cr);
    } else for (int i=0; i<22; ++i) {
        int h=MAX(2,c->levels[i]);
        ink(cr,c->levels[i] ? (c->blue ? 0x1684f8 : 0xb73add) : 0xb6b6b6,1);
        rounded(cr,2+3*i,mid-h/2.,2,h,1);
        cairo_fill(cr);
    }
    return TRUE;
}
void tape_wave(int tag, const uint8_t *levels, size_t count, bool silent) {
    Control *c=find(tag);
    if (!c || c->kind!=25 || count!=sizeof(c->levels)) return;
    if (c->silent==silent && !memcmp(c->levels,levels,count)) return;
    if (c->silent!=silent) atk_object_set_description(gtk_widget_get_accessible(c->widget),
        silent ? (tape_english ? "No audio" : "Звук не поступает") : "");
    c->silent=silent;
    memcpy(c->levels,levels,count);
    gtk_widget_queue_draw(c->widget);
}
// The accessible value comes from GTK. A multi-file meter also shows the
// individual file boundaries along its single shared percentage scale.
static gboolean progress(GtkWidget *widget, cairo_t *cr, gpointer data) {
    Control *c=data;
    if (!c->count) return FALSE;
    double width=gtk_widget_get_allocated_width(widget), start=0;
    for (int i=0; i<=c->count; ++i) {
        double end=i==c->count ? width : width*c->cuts[i]/10000.;
        double gap=MIN(2,(end-start)*.25);
        cairo_save(cr);
        rounded(cr,start+gap/2,2,end-start-gap,10,MIN(4,(end-start-gap)/2));
        cairo_clip(cr);
        ink(cr,0x939597,.35);
        cairo_paint(cr);
        ink(cr,0x087cef,1);
        cairo_rectangle(cr,0,2,width*c->value/10000.,10);
        cairo_fill(cr);
        cairo_restore(cr);
        start=end;
    }
    return TRUE;
}
void tape_progress(int tag, int value, const int32_t *cuts, size_t count) {
    Control *c=find(tag);
    if (!c || c->kind!=34 || count>G_N_ELEMENTS(c->cuts) || (count && !cuts)) return;
    for (size_t i=0; i<count; ++i)
        if (cuts[i]<=(i ? cuts[i-1] : 0) || cuts[i]>=10000) return;
    if (count) memcpy(c->cuts,cuts,count*sizeof(*cuts));
    c->count=count;
    c->value=CLAMP(value,0,10000);
    gtk_progress_bar_set_fraction(GTK_PROGRESS_BAR(c->widget),c->value/10000.);
    gtk_widget_queue_draw(c->widget);
}
static void switched(GtkSwitch *sw, GParamSpec *spec, gpointer data) {
    (void)sw; (void)spec;
    post(GPOINTER_TO_INT(data));
}
static gboolean seek(GtkWidget *widget, GdkEventButton *event, gpointer data) {
    (void)widget;
    Control *c=data;
    if (event->button==1) {
        if (event->type==GDK_BUTTON_PRESS) c->dragging=true;
        if (event->type==GDK_BUTTON_RELEASE && c->dragging) { c->dragging=false; post(c->tag); }
    }
    return FALSE;
}
static void moved(GtkRange *range, gpointer data) {
    (void)range;
    Control *c=data;
    if (!c->dragging) post(c->tag);
}
void tape_control(int k, int tag, int x, int y, int w, int h, SLICE(label), SLICE(value)) {
    g_autofree char *s=tape_string(label,labelN), *v=tape_string(value,valueN);
    if (!s || !v) return;
    GtkWidget *widget, *entry=NULL;
    if (k<=3 || k==20 || k==22 || k==23) {
        widget=caption(s,h);
        if (k==1) style(widget,"small");
        if (k==2) style(widget,"section");
        if (k==3) style(widget,"title");
        if (k==20) style(widget,"status");
        if (k==22) style(widget,"brand");
        if (k==23) style(widget,"done");
    } else if (k==9) {
        widget=gtk_switch_new();
        gtk_switch_set_active(GTK_SWITCH(widget),v[0]=='1');
        g_signal_connect(widget,"notify::active",G_CALLBACK(switched),GINT_TO_POINTER(tag));
    } else if (k==10 || k==11 || k==12 || k==32) {
        if (k==12) {
            widget=gtk_combo_box_text_new_with_entry();
            entry=gtk_bin_get_child(GTK_BIN(widget));
        } else entry=widget=gtk_entry_new();
        gtk_entry_set_width_chars(GTK_ENTRY(entry),1);
        gtk_entry_set_visibility(GTK_ENTRY(entry),k!=11);
        gtk_entry_set_placeholder_text(GTK_ENTRY(entry),s);
        gtk_entry_set_text(GTK_ENTRY(entry),v);
        if (k==32) { gtk_editable_set_editable(GTK_EDITABLE(entry),FALSE); style(widget,"command"); }
        if (widget!=entry) describe(entry,s);
    } else if (k==13 || k==17 || k==18) {
        widget=gtk_box_new(GTK_ORIENTATION_HORIZONTAL,0);
        style(widget,k==13 ? "rule" : k==17 ? "sidebar" : "card");
    } else if (k==14 || k==29) {
        widget=strchr(v,' ') ? gtk_image_new() : gtk_box_new(GTK_ORIENTATION_HORIZONTAL,0);
        style(widget,k==14 || strchr(v,' ') ? "badge" : "card");
        mark(widget,v);
    } else if (k==16) {
        widget=gtk_image_new();
        set_glyph(widget,v);
        style(widget,"dim");
    } else if (k==19) {
        widget=gtk_combo_box_text_new();
        g_signal_connect(widget,"changed",G_CALLBACK(action),GINT_TO_POINTER(tag));
    } else if (k==21) {
        widget=gtk_scrolled_window_new(NULL,NULL);
        gtk_scrolled_window_set_policy(GTK_SCROLLED_WINDOW(widget),GTK_POLICY_NEVER,GTK_POLICY_AUTOMATIC);
        entry=gtk_text_view_new();
        gtk_text_view_set_wrap_mode(GTK_TEXT_VIEW(entry),GTK_WRAP_WORD_CHAR);
        gtk_text_view_set_left_margin(GTK_TEXT_VIEW(entry),6);
        gtk_text_view_set_right_margin(GTK_TEXT_VIEW(entry),6);
        gtk_text_buffer_set_text(gtk_text_view_get_buffer(GTK_TEXT_VIEW(entry)),v,-1);
        describe(entry,s);
        gtk_container_add(GTK_CONTAINER(widget),entry);
    } else if (k==25) widget=gtk_drawing_area_new();
    else if (k==30) {
        widget=gtk_scale_new_with_range(GTK_ORIENTATION_HORIZONTAL,0,10000,1);
        gtk_scale_set_draw_value(GTK_SCALE(widget),FALSE);
        gtk_range_set_value(GTK_RANGE(widget),atoi(v));
    } else if (k==34) widget=gtk_progress_bar_new();
    else widget=button(k,tag,s,v);
    if (*s) describe(widget,s);
    Control *c=attach(widget,k,tag,x,y,w,h);
    c->entry=entry;
    if (k==25) {
        c->blue=!strcmp(v,"blue");
        g_signal_connect(widget,"draw",G_CALLBACK(wave),c);
    } else if (k==30) {
        g_signal_connect(widget,"button-press-event",G_CALLBACK(seek),c);
        g_signal_connect(widget,"button-release-event",G_CALLBACK(seek),c);
        g_signal_connect(widget,"value-changed",G_CALLBACK(moved),c);
    } else if (k==34) {
        g_signal_connect(widget,"draw",G_CALLBACK(progress),c);
        tape_progress(tag,atoi(v)*100,NULL,0);
    }
}
void tape_set_icon(int tag, SLICE(label), SLICE(glyph)) {
    Control *c=find(tag);
    if (!c || c->kind!=33) return;
    g_autofree char *s=tape_string(label,labelN), *g=tape_string(glyph,glyphN);
    if (!s || !g) return;
    describe(c->widget,s);
    set_glyph(g_object_get_data(G_OBJECT(c->widget),"glyph"),g);
    if (!strcmp(g,"checkmark")) style(c->widget,"done");
    else gtk_style_context_remove_class(gtk_widget_get_style_context(c->widget),"done");
}
void tape_set(int tag, SLICE(value), bool add) {
    Control *c=find(tag);
    if (!c) return;
    g_autofree char *s=tape_string(value,valueN);
    if (!s) return;
    GtkWidget *w=c->widget;
    updating=true;
    if (add && GTK_IS_COMBO_BOX_TEXT(w)) {
        if (*s) gtk_combo_box_text_append_text(GTK_COMBO_BOX_TEXT(w),s);
        else gtk_combo_box_text_remove_all(GTK_COMBO_BOX_TEXT(w));
    } else if (c->kind==19) gtk_combo_box_set_active(GTK_COMBO_BOX(w),atoi(s));
    else if (c->kind==9) gtk_switch_set_active(GTK_SWITCH(w),*s=='1');
    else if (c->kind==21) gtk_text_buffer_set_text(gtk_text_view_get_buffer(GTK_TEXT_VIEW(c->entry)),s,-1);
    else if (c->entry) gtk_entry_set_text(GTK_ENTRY(c->entry),s);
    else if (c->kind==29) mark(w,s);
    else if (c->kind==30) { if (!c->dragging) gtk_range_set_value(GTK_RANGE(w),atoi(s)); }
    else if (c->kind==34) tape_progress(tag,atoi(s)*100,NULL,0);
    else if (GTK_IS_LABEL(w) && strcmp(s,gtk_label_get_text(GTK_LABEL(w)))) {
        gtk_label_set_text(GTK_LABEL(w),s);
        describe(w,s);
    }
    updating=false;
}
size_t tape_get(int tag, char *out, size_t cap) {
    if (tag<0) return choose_path(tag,out,cap);
    Control *c=find(tag);
    if (!c) return 0;
    GtkWidget *w=c->widget;
    if (c->kind==21) {
        GtkTextBuffer *buf=gtk_text_view_get_buffer(GTK_TEXT_VIEW(c->entry));
        GtkTextIter start,end;
        gtk_text_buffer_get_bounds(buf,&start,&end);
        g_autofree char *s=gtk_text_buffer_get_text(buf,&start,&end,FALSE);
        return tape_utf8(s,out,cap);
    }
    if (c->entry) return tape_utf8(gtk_entry_get_text(GTK_ENTRY(c->entry)),out,cap);
    int number;
    if (c->kind==9) number=gtk_switch_get_active(GTK_SWITCH(w));
    else if (c->kind==19) number=gtk_combo_box_get_active(GTK_COMBO_BOX(w));
    else if (c->kind==30) number=gtk_range_get_value(GTK_RANGE(w));
    else if (c->kind==34) number=c->value/100;
    else return tape_utf8(atk_object_get_name(gtk_widget_get_accessible(w)),out,cap);
    char text[24];
    g_snprintf(text,sizeof(text),"%d",number);
    return tape_utf8(text,out,cap);
}

// Render only this process's GTK widgets, never the display or other apps.
typedef struct { char *bytes; size_t len, cap; } Png;
static cairo_status_t png_chunk(void *data, const unsigned char *bytes, unsigned n) {
    Png *png=data;
    if (n>png->cap-png->len) return CAIRO_STATUS_WRITE_ERROR;
    memcpy(png->bytes+png->len,bytes,n);
    png->len+=n;
    return CAIRO_STATUS_SUCCESS;
}
size_t tape_snapshot(int which, char *out, size_t cap) {
    Png png={.bytes=out,.cap=cap};
    cairo_surface_t *image;
    if (which==2 || which==4) {
        if (!canvas) return 0;
        cairo_surface_t *icon=cairo_get_target(canvas);
        if (which==2) image=cairo_surface_reference(icon);
        else {
            const int colors[]={0x8bc5ef,0x457db9,0x075be6,0xe1ecf5,0x202129,0x888888};
            image=cairo_image_surface_create(CAIRO_FORMAT_ARGB32,6*232,112);
            cairo_t *cr=cairo_create(image);
            for (int i=0; i<6; ++i) {
                ink(cr,colors[i],1);
                cairo_rectangle(cr,i*232,0,232,112);
                cairo_fill(cr);
                cairo_set_source_surface(cr,icon,i*232+(232-cairo_image_surface_get_width(icon))/2,20);
                cairo_paint(cr);
            }
            cairo_destroy(cr);
        }
    } else {
        Form *f=&forms[which!=0];
        GtkWidget *widget=which==3 ? f->window : f->layout;
        // Allow pending configure-events and a layout pass after a window resize.
        gint64 until=g_get_monotonic_time()+50000;
        while (g_get_monotonic_time()<until) {
            if (!g_main_context_iteration(NULL,FALSE)) g_usleep(1000);
        }
        gtk_container_check_resize(GTK_CONTAINER(f->window));
        int w=gtk_widget_get_allocated_width(widget), h=gtk_widget_get_allocated_height(widget);
        image=cairo_image_surface_create(CAIRO_FORMAT_ARGB32,w,h);
        cairo_t *cr=cairo_create(image);
        gtk_render_background(gtk_widget_get_style_context(f->layout),cr,0,0,w,h);
        gtk_widget_draw(widget,cr);
        cairo_destroy(cr);
    }
    cairo_status_t result=cairo_surface_write_to_png_stream(image,png_chunk,&png);
    cairo_surface_destroy(image);
    return result==CAIRO_STATUS_SUCCESS ? png.len : 0;
}
