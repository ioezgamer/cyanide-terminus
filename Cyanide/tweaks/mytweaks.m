//
//  mytweaks.m
//  "Mis Tweaks": cinco cambios one-shot en vivo sobre SpringBoard via RemoteCall.
//
#import <Foundation/Foundation.h>
#import <math.h>
#import <string.h>
#import <unistd.h>
#import "mytweaks.h"
#import "remote_objc.h"
#import "sb_walk.h"
#import "../TaskRop/RemoteCall.h"   // remote_read / remote_write
#import "../LogTextView.h"          // log_user
#import "../utils/ProcessTelemetry.h" // CyanideSystemUsageSampler (sampler seguro)

// ---- Enumeracion device-safe de las paginas del Home ----
// Molde: ds_dots_refresh_icons (darksword_tweaks.m) ->
//   SBIconController sharedInstance -> iconManager -> rootFolderController
//   -> rootFolderView -> iconListViews -> r_array_items_of_class.
static uint64_t mt_icon_controller(void)
{
    uint64_t cls = r_class("SBIconController");
    if (!cls) return 0;
    uint64_t ctrl = r_responds_main(cls, "sharedInstance")
        ? r_msg2_main(cls, "sharedInstance", 0, 0, 0, 0) : 0;
    return r_is_objc_ptr(ctrl) ? ctrl : 0;
}

static uint64_t mt_icon_manager(uint64_t ctrl)
{
    uint64_t mgr = r_is_objc_ptr(ctrl) && r_responds_main(ctrl, "iconManager")
        ? r_msg2_main(ctrl, "iconManager", 0, 0, 0, 0) : 0;
    return r_is_objc_ptr(mgr) ? mgr : 0;
}

static uint64_t mt_root_folder_view(void)
{
    uint64_t ctrl = mt_icon_controller();
    uint64_t mgr  = mt_icon_manager(ctrl);
    uint64_t root = r_is_objc_ptr(mgr) && r_responds_main(mgr, "rootFolderController")
        ? r_msg2_main(mgr, "rootFolderController", 0, 0, 0, 0) : 0;
    uint64_t rv = r_is_objc_ptr(root) && r_responds_main(root, "rootFolderView")
        ? r_msg2_main(root, "rootFolderView", 0, 0, 0, 0) : 0;
    return r_is_objc_ptr(rv) ? rv : 0;
}

static int mt_home_list_views(uint64_t *out, int cap)
{
    int n = 0;
    uint64_t rootView = mt_root_folder_view();
    if (r_is_objc_ptr(rootView) && r_responds_main(rootView, "iconListViews")) {
        uint64_t pages = r_msg2_main_retained(rootView, "iconListViews");
        if (r_is_objc_ptr(pages)) {
            n = r_array_items_of_class(pages, r_class("SBIconListView"), out, cap);
            r_release(pages);
        }
    }
    if (n == 0)   // fallback: recorrido de ventanas en main thread
        n = sb_collect_views_in_windows_main(r_class("SBIconListView"), out, cap);
    return n;
}

// =====================================================================
// 1. FLIP 180 DEL HOME
//    Molde del setTransform raw: darksword_layout.m (identity {1,0,0,1,0,0}).
//    Girar 180 = CGAffineTransform {-1,0,0,-1,0,0}. CGFloat==double en arm64.
// =====================================================================
bool mytweaks_flip_home_in_session(void)
{
    static uint64_t lists[64];
    int n = mt_home_list_views(lists, 64);
    if (n <= 0) { log_user("[MYTWEAKS] flip: no se hallaron SBIconListView.\n"); return false; }

    double flip[6] = { -1.0, 0.0, 0.0, -1.0, 0.0, 0.0 };
    int applied = 0;
    for (int i = 0; i < n; i++) {
        if (!r_is_objc_ptr(lists[i]) || !r_responds_main(lists[i], "setTransform:")) continue;
        r_msg2_main_raw(lists[i], "setTransform:", flip, sizeof(flip),
                        NULL, 0, NULL, 0, NULL, 0);
        if (r_last_main_ok()) applied++;
    }
    log_user("[MYTWEAKS] flip: %d/%d paginas giradas.\n", applied, n);
    return applied > 0;
}

// =====================================================================
// 2. ESQUINAS REDONDAS EN ICONOS
//    Molde del acceso a _iconImageView + layer setCornerRadius: themer.m.
// =====================================================================
static uint64_t mt_icon_image_view(uint64_t iconView)
{
    uint64_t iiv = r_ivar_value(iconView, "_iconImageView");
    if (!r_is_objc_ptr(iiv) && r_responds_main(iconView, "_iconImageView"))
        iiv = r_msg2_main(iconView, "_iconImageView", 0, 0, 0, 0);
    return r_is_objc_ptr(iiv) ? iiv : 0;
}

bool mytweaks_round_icons_in_session(double radius)
{
    static uint64_t lists[64];
    int nLists = mt_home_list_views(lists, 64);
    // Incluir el dock (sus SBIconView tambien).
    uint64_t rootView = mt_root_folder_view();
    uint64_t dock = r_is_objc_ptr(rootView) && r_responds_main(rootView, "dockListView")
        ? r_msg2_main(rootView, "dockListView", 0, 0, 0, 0) : 0;
    if (r_is_objc_ptr(dock) && nLists < 64) lists[nLists++] = dock;
    if (nLists <= 0) { log_user("[MYTWEAKS] iconos: sin listas.\n"); return false; }

    uint64_t iconViewCls = r_class("SBIconView");
    static uint64_t icons[256];
    int total = 0, done = 0;
    for (int l = 0; l < nLists; l++) {
        int ni = sb_collect_views_main(lists[l], iconViewCls, icons, 256);
        for (int i = 0; i < ni; i++) {
            total++;
            uint64_t iiv = mt_icon_image_view(icons[i]);
            if (!iiv || !r_responds_main(iiv, "layer")) continue;
            uint64_t layer = r_msg2_main(iiv, "layer", 0, 0, 0, 0);
            if (!r_is_objc_ptr(layer)) continue;

            double rad = radius;
            if (rad <= 0.0) {   // auto: ~22.5% del ancho
                struct { double x, y, w, h; } b = {0};
                if (r_responds_main(layer, "bounds") &&
                    r_msg2_main_struct_ret(layer, "bounds", &b, sizeof(b),
                        NULL,0,NULL,0,NULL,0,NULL,0) && b.w > 0.0)
                    rad = b.w * 0.225;
                else
                    rad = 15.0;
            }
            r_msg2_main_raw(layer, "setCornerRadius:", &rad, sizeof(rad),
                            NULL, 0, NULL, 0, NULL, 0);
            bool ok = r_last_main_ok();
            if (r_responds_main(layer, "setMasksToBounds:"))
                r_msg2_main(layer, "setMasksToBounds:", 1, 0, 0, 0);
            if (ok) done++;
        }
    }
    log_user("[MYTWEAKS] iconos: %d/%d con esquinas redondas.\n", done, total);
    return done > 0;
}

// =====================================================================
// 3. DOCK DE COLOR SOLIDO
//    Molde: ds_replace_dock_glass_view (darksword_tweaks.m:1002-1043).
// =====================================================================
static uint64_t mt_dock_view(void)
{
    uint64_t rootView = mt_root_folder_view();
    uint64_t dock = r_is_objc_ptr(rootView) && r_responds_main(rootView, "dockView")
        ? r_msg2_main(rootView, "dockView", 0, 0, 0, 0) : 0;
    return (r_is_objc_ptr(dock) && r_responds_main(dock, "backgroundView") &&
            r_responds_main(dock, "dockListView")) ? dock : 0;
}

static uint64_t mt_make_color(double r, double g, double b, double a)
{
    uint64_t cls = r_class("UIColor");
    if (!cls) return 0;
    uint64_t c = r_msg2_main_raw(cls, "colorWithRed:green:blue:alpha:",
                                 &r, sizeof(r), &g, sizeof(g),
                                 &b, sizeof(b), &a, sizeof(a));
    return r_is_objc_ptr(c) ? c : 0;
}

bool mytweaks_solid_dock_in_session(double r, double g, double b, double a)
{
    uint64_t dock  = mt_dock_view();
    if (!dock) { log_user("[MYTWEAKS] dock: este Home no tiene dock editable.\n"); return false; }
    uint64_t glass = r_msg2_main(dock, "backgroundView", 0, 0, 0, 0);
    uint64_t icons = r_msg2_main(dock, "dockListView", 0, 0, 0, 0);
    if (!r_is_objc_ptr(glass) || !r_is_objc_ptr(icons)) {
        log_user("[MYTWEAKS] dock: sin fondo/iconos.\n"); return false;
    }

    // Dock viejo (sin glass): basta setBackgroundColor sobre el backgroundView.
    if (!r_responds_main(dock, "_applyGlass")) {
        uint64_t col = mt_make_color(r, g, b, a);
        if (col) r_msg2_main(glass, "setBackgroundColor:", col, 0, 0, 0);
        log_user("[MYTWEAKS] dock: color aplicado al backgroundView separado.\n");
        return r_last_main_ok();
    }

    // iOS 27: swap del glass por una UIView plana con color.
    uint64_t name = r_alloc_str("_glassView");
    uint64_t cls  = name ? r_dlsym_call(R_TIMEOUT, "object_getClass", dock, 0,0,0,0,0,0,0) : 0;
    uint64_t ivar = cls  ? r_dlsym_call(R_TIMEOUT, "class_getInstanceVariable",
                                        cls, name, 0,0,0,0,0,0) : 0;
    uint64_t held = ivar ? r_dlsym_call(R_TIMEOUT, "object_getIvar", dock, ivar, 0,0,0,0,0,0) : 0;
    if (name) r_free(name);
    if (!ivar || held != glass) {
        log_user("[MYTWEAKS] dock: ivar _glassView no confirmado; nada cambiado.\n");
        return false;
    }

    uint64_t plain = r_msg2_main(r_class("UIView"), "new", 0, 0, 0, 0);
    if (!r_is_objc_ptr(plain) || !r_last_main_ok()) return false;
    uint64_t col = mt_make_color(r, g, b, a);
    if (col) r_msg2_main(plain, "setBackgroundColor:", col, 0, 0, 0);

    r_msg2_main(dock, "addSubview:", plain, 0, 0, 0);
    if (!r_last_main_ok()) { r_msg2_main(plain, "release", 0,0,0,0); return false; }
    r_dlsym_call(R_TIMEOUT, "object_setIvarWithStrongDefault", dock, ivar, plain, 0,0,0,0,0);
    if (r_msg2_main(dock, "backgroundView", 0, 0, 0, 0) != plain) {
        r_msg2_main(plain, "removeFromSuperview", 0, 0, 0, 0);
        log_user("[MYTWEAKS] dock: no se pudo cambiar el glass view.\n");
        return false;
    }
    r_msg2_main(plain, "addSubview:", icons, 0, 0, 0);
    if (r_msg2_main(icons, "superview", 0, 0, 0, 0) != plain) {
        r_dlsym_call(R_TIMEOUT, "object_setIvarWithStrongDefault", dock, ivar, glass, 0,0,0,0,0);
        r_msg2_main(plain, "removeFromSuperview", 0, 0, 0, 0);
        log_user("[MYTWEAKS] dock: no se pudieron mover los iconos.\n");
        return false;
    }
    r_msg2_main(glass, "removeFromSuperview", 0, 0, 0, 0);
    bool ok = r_last_main_ok();
    r_msg2_main(dock, "setNeedsLayout", 0, 0, 0, 0);
    r_msg2_main(dock, "layoutIfNeeded", 0, 0, 0, 0);
    log_user("[MYTWEAKS] dock: glass reemplazado por color solido ok=%d.\n", ok);
    return ok;
}

// =====================================================================
// 4. OCULTAR NOTIFICACIONES DEL LOCK SCREEN
//    Molde: CoverSheet -> mainPage -> combinedListViewController -> view setHidden.
//    (darksword_tweaks.m:1623-1680, axonlite.m:549-604)
// =====================================================================
static uint64_t mt_cover_sheet_window(void)
{
    uint64_t app = r_msg2_main(r_class("UIApplication"), "sharedApplication", 0, 0, 0, 0);
    uint64_t windows = r_is_objc_ptr(app) ? r_msg2_main_retained(app, "windows") : 0;
    if (!r_is_objc_ptr(windows)) return 0;
    static uint64_t list[80];
    int n = r_array_items_of_class(windows, 0, list, 80);
    uint64_t coverCls = r_class("SBCoverSheetWindow");
    uint64_t selKind = r_sel("isKindOfClass:");
    uint64_t found = 0;
    for (int i = 0; i < n && !found; i++) {
        if (r_is_objc_ptr(coverCls) && (r_msg(list[i], selKind, coverCls, 0, 0, 0) & 0xff))
            found = list[i];
    }
    r_release(windows);
    return found;
}

static uint64_t mt_cover_sheet_controller(uint64_t window)
{
    uint64_t root = r_is_objc_ptr(window) ? r_msg2_main(window, "rootViewController", 0,0,0,0) : 0;
    if (!r_is_objc_ptr(root)) return 0;
    if (r_responds_main(root, "loadViewIfNeeded")) r_msg2_main(root, "loadViewIfNeeded", 0,0,0,0);

    uint64_t cs = r_responds_main(root, "coverSheetViewController")
        ? r_msg2_main(root, "coverSheetViewController", 0,0,0,0) : 0;
    if (!r_is_objc_ptr(cs)) cs = r_ivar_value(root, "_coverSheetViewController");
    if (!r_is_objc_ptr(cs)) {
        if (r_responds_main(root, "mainPageContentViewController")) cs = root;
    }
    return r_is_objc_ptr(cs) ? cs : 0;
}

bool mytweaks_hide_lock_notifications_in_session(void)
{
    uint64_t window = mt_cover_sheet_window();
    uint64_t cs     = mt_cover_sheet_controller(window);
    if (!cs) { log_user("[MYTWEAKS] lock: no se encontro el CoverSheet.\n"); return false; }
    if (r_responds_main(cs, "loadViewIfNeeded")) r_msg2_main(cs, "loadViewIfNeeded", 0,0,0,0);

    uint64_t mainPage = r_responds_main(cs, "mainPageContentViewController")
        ? r_msg2_main(cs, "mainPageContentViewController", 0,0,0,0) : 0;
    if (!r_is_objc_ptr(mainPage)) mainPage = r_ivar_value(cs, "_mainPageContentViewController");
    if (!r_is_objc_ptr(mainPage)) { log_user("[MYTWEAKS] lock: sin mainPage.\n"); return false; }
    if (r_responds_main(mainPage, "loadViewIfNeeded")) r_msg2_main(mainPage, "loadViewIfNeeded", 0,0,0,0);

    uint64_t combined = r_responds_main(mainPage, "combinedListViewController")
        ? r_msg2_main(mainPage, "combinedListViewController", 0,0,0,0) : 0;
    if (!r_is_objc_ptr(combined)) combined = r_ivar_value(mainPage, "_combinedListViewController");
    if (!r_is_objc_ptr(combined)) { log_user("[MYTWEAKS] lock: sin combinedListViewController.\n"); return false; }

    uint64_t view = r_responds_main(combined, "view") ? r_msg2_main(combined, "view", 0,0,0,0) : 0;
    if (!r_is_objc_ptr(view)) { log_user("[MYTWEAKS] lock: la lista no tiene view.\n"); return false; }

    r_msg2_main(view, "setHidden:", 1, 0, 0, 0);
    bool ok = r_last_main_ok() && (r_msg2_main(view, "isHidden", 0,0,0,0) & 1);
    log_user("[MYTWEAKS] lock: lista de notificaciones oculta=%d.\n", ok);
    return ok;
}

// =====================================================================
// 5. CARPETAS 4x4
//    Molde: patch_homescreen_grid (sbcustomizer.m) con SBIconLocationFolder.
// =====================================================================
static uint64_t mt_try0(uint64_t o, const char *s)
{
    if (!r_is_objc_ptr(o) || !r_responds_main(o, s)) return 0;
    uint64_t v = r_msg2_main(o, s, 0, 0, 0, 0);
    return r_is_objc_ptr(v) ? v : 0;
}

bool mytweaks_folder_grid_in_session(int cols, int rows)
{
    uint64_t ctrl = mt_icon_controller();
    uint64_t mgr  = mt_icon_manager(ctrl);
    if (!mgr) { log_user("[MYTWEAKS] carpetas: sin iconManager.\n"); return false; }

    bool providerOK = false;
    uint64_t provider = mt_try0(mgr, "listLayoutProvider");
    if (provider && r_responds_main(provider, "layoutForIconLocation:")) {
        uint64_t loc = r_cfstr("SBIconLocationFolder");
        uint64_t layout = loc ? r_msg2_main(provider, "layoutForIconLocation:", loc, 0, 0, 0) : 0;
        uint64_t cfg = mt_try0(layout, "layoutConfiguration");
        if (cfg && r_responds_main(cfg, "setNumberOfPortraitColumns:")) {
            r_msg2_main(cfg, "setNumberOfPortraitColumns:", (uint64_t)cols, 0, 0, 0);
            providerOK = r_last_main_ok();
            if (r_responds_main(cfg, "setNumberOfPortraitRows:"))
                r_msg2_main(cfg, "setNumberOfPortraitRows:", (uint64_t)rows, 0, 0, 0);
            if (r_responds_main(cfg, "setNumberOfLandscapeColumns:"))
                r_msg2_main(cfg, "setNumberOfLandscapeColumns:", (uint64_t)cols, 0, 0, 0);
            if (r_responds_main(cfg, "setNumberOfLandscapeRows:"))
                r_msg2_main(cfg, "setNumberOfLandscapeRows:", (uint64_t)rows, 0, 0, 0);
            log_user("[MYTWEAKS] carpetas: layoutConfiguration %dx%d ok=%d.\n", cols, rows, providerOK);
        } else {
            log_user("[MYTWEAKS] carpetas: cfg sin setNumberOfPortraitColumns:.\n");
        }
    } else {
        log_user("[MYTWEAKS] carpetas: sin listLayoutProvider.\n");
    }
    return providerOK;
}

// =====================================================================
// 6 + 7. LATIDO DEL HOME (CABasicAnimation pura sobre las capas de iconos)
//    Enfoque confirmado: NO toca el motor cylinder.m. Agrega una animacion
//    aditiva autoreverse infinita a _iconImageView.layer de cada icono, como
//    el molde mytweaks_round_icons_in_session. Se revierte con un respring
//    (respring reconstruye SpringBoard y sus capas). Aditiva => sin saltos.
// =====================================================================

// Construye una CABasicAnimation(keyPath) aditiva from->to, autoreverse, repeat
// infinito, con easeInEaseOut. Retenida (+1) para sobrevivir entre llamadas.
static uint64_t mt_breath_anim(const char *keyPath, double from, double to, double dur)
{
    uint64_t animCls = r_class("CABasicAnimation");
    uint64_t kp = r_cfstr(keyPath);
    uint64_t anim = (animCls && kp) ? r_msg2_main(animCls, "animationWithKeyPath:", kp, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(anim)) return 0;
    r_msg2_main(anim, "retain", 0, 0, 0, 0);

    uint64_t numCls = r_class("NSNumber");
    uint64_t fromN = r_msg2_main_raw(r_msg2_main(numCls, "alloc", 0,0,0,0), "initWithDouble:",
                                     &from, sizeof(from), NULL,0,NULL,0,NULL,0);
    uint64_t toN   = r_msg2_main_raw(r_msg2_main(numCls, "alloc", 0,0,0,0), "initWithDouble:",
                                     &to, sizeof(to), NULL,0,NULL,0,NULL,0);
    if (r_is_objc_ptr(fromN)) r_msg2_main(anim, "setFromValue:", fromN, 0, 0, 0);
    if (r_is_objc_ptr(toN))   r_msg2_main(anim, "setToValue:",   toN,   0, 0, 0);

    r_msg2_main_raw(anim, "setDuration:", &dur, sizeof(dur), NULL,0,NULL,0,NULL,0);
    float rc = HUGE_VALF;
    r_msg2_main_raw(anim, "setRepeatCount:", &rc, sizeof(rc), NULL,0,NULL,0,NULL,0);
    r_msg2_main(anim, "setAutoreverses:", 1, 0, 0, 0);
    r_msg2_main(anim, "setAdditive:", 1, 0, 0, 0);

    uint64_t tf = r_msg2_main(r_class("CAMediaTimingFunction"), "functionWithName:",
                              r_cfstr("easeInEaseOut"), 0, 0, 0);
    if (r_is_objc_ptr(tf)) r_msg2_main(anim, "setTimingFunction:", tf, 0, 0, 0);
    return anim;
}

// Aplica el latido a cada _iconImageView.layer del Home (+ dock). scaleDelta y
// opacityDelta son los deltas aditivos del pico; dur = medio periodo en seg.
static bool mt_apply_breathing(double scaleDelta, double opacityDelta, double dur)
{
    static uint64_t lists[64];
    int nLists = mt_home_list_views(lists, 64);
    uint64_t rootView = mt_root_folder_view();
    uint64_t dock = r_is_objc_ptr(rootView) && r_responds_main(rootView, "dockListView")
        ? r_msg2_main(rootView, "dockListView", 0, 0, 0, 0) : 0;
    if (r_is_objc_ptr(dock) && nLists < 64) lists[nLists++] = dock;
    if (nLists <= 0) { log_user("[MYTWEAKS] latido: sin listas de iconos.\n"); return false; }

    uint64_t scaleAnim = mt_breath_anim("transform.scale", 0.0, scaleDelta, dur);
    uint64_t opAnim    = (opacityDelta != 0.0)
        ? mt_breath_anim("opacity", 0.0, opacityDelta, dur) : 0;
    if (!scaleAnim) { log_user("[MYTWEAKS] latido: no se pudo crear la animacion.\n"); return false; }

    uint64_t kScale = r_cfstr("mtBreathScale");
    uint64_t kOp    = r_cfstr("mtBreathOpacity");
    uint64_t iconViewCls = r_class("SBIconView");
    static uint64_t icons[256];
    int total = 0, done = 0;
    for (int l = 0; l < nLists; l++) {
        int ni = sb_collect_views_main(lists[l], iconViewCls, icons, 256);
        for (int i = 0; i < ni; i++) {
            total++;
            uint64_t iiv = mt_icon_image_view(icons[i]);
            if (!iiv || !r_responds_main(iiv, "layer")) continue;
            uint64_t layer = r_msg2_main(iiv, "layer", 0, 0, 0, 0);
            if (!r_is_objc_ptr(layer)) continue;
            r_msg2_main(layer, "addAnimation:forKey:", scaleAnim, kScale, 0, 0);
            if (opAnim) r_msg2_main(layer, "addAnimation:forKey:", opAnim, kOp, 0, 0);
            if (r_last_main_ok()) done++;
        }
    }
    log_user("[MYTWEAKS] latido: %d/%d iconos animados (scale+%.3f, op%.3f, %.1fs).\n",
             done, total, scaleDelta, opacityDelta, dur);
    return done > 0;
}

// 6. Casa Viva: latido suave y constante.
bool mytweaks_living_home_in_session(void)
{
    return mt_apply_breathing(0.030 /* +3% */, -0.06 /* -6% alpha */, 3.4 /* seg */);
}

// 7. Signos Vitales: la carga del sistema define la intensidad del latido.
//    Muestreo local y SEGURO (host_statistics64 / host_processor_info, elegidos
//    por no panicar con Terminus activo). CPU -> velocidad; RAM -> amplitud.
bool mytweaks_vital_signs_in_session(void)
{
    double cpu = 0.0, memFrac = 0.0;
    @autoreleasepool {
        CyanideSystemUsageSampler *s = [CyanideSystemUsageSampler new];
        CyanideSystemUsage u = [s sample];   // 1a lectura: haveCPU puede ser NO
        usleep(300000);                      // 300 ms para una ventana de CPU
        u = [s sample];                       // 2a lectura: CPU valida
        if (u.haveCPU) cpu = u.cpuFraction;   // 0..1
        if (cpu < 0.0) cpu = 0.0; if (cpu > 1.0) cpu = 1.0;
        unsigned long long phys = (unsigned long long)[NSProcessInfo processInfo].physicalMemory;
        if (phys > 0) memFrac = (double)u.usedMemoryBytes / (double)phys;
        if (memFrac < 0.0) memFrac = 0.0; if (memFrac > 1.0) memFrac = 1.0;
    }
    // RAM alta -> pico mas grande; CPU alta -> periodo mas corto (late mas rapido).
    double scaleDelta   = 0.020 + 0.060 * memFrac;   // +2%..+8%
    double opacityDelta = -(0.04 + 0.08 * cpu);      // -4%..-12%
    double dur          = 3.8 - 2.4 * cpu;           // 3.8s (idle) -> 1.4s (full)
    if (dur < 1.2) dur = 1.2;
    log_user("[MYTWEAKS] signos vitales: cpu=%.0f%% ram=%.0f%% -> dur=%.1fs scale+%.3f.\n",
             cpu * 100.0, memFrac * 100.0, dur, scaleDelta);
    return mt_apply_breathing(scaleDelta, opacityDelta, dur);
}
