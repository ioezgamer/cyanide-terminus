//
//  mytweaks.m
//  "Mis Tweaks": cinco cambios one-shot en vivo sobre SpringBoard via RemoteCall.
//
#import <Foundation/Foundation.h>
#import <math.h>
#import <stdio.h>
#import <string.h>
#import <stdlib.h>
#import <unistd.h>
#import "mytweaks.h"
#import "remote_objc.h"
#import "sb_walk.h"
#import "../TaskRop/RemoteCall.h"   // remote_read / remote_write
#import "../LogTextView.h"          // log_user

// Respiro para SpringBoard entre iconos (definido mas abajo). Se usa en
// funciones que aparecen antes de su definicion, por eso se declara aqui.
static void mt_breathe(int processed);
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

// Vista de la etiqueta (nombre) de un icono, probando selectores conocidos.
// 0 si esta version no la expone (el llamador simplemente no hace nada).
static uint64_t mt_icon_label_view(uint64_t iconView)
{
    static const char *sels[] = { "_labelView", "labelView", "_iconLabelView",
                                  "_labelImageView", "_label", NULL };
    for (int s = 0; sels[s]; s++) {
        if (r_responds_main(iconView, sels[s])) {
            uint64_t v = r_msg2_main(iconView, sels[s], 0, 0, 0, 0);
            if (r_is_objc_ptr(v)) return v;
        }
    }
    return 0;
}

// =====================================================================
// VIA RAPIDA (bulk): el loop corre DENTRO de SpringBoard. Cada SBIconListView
// ya expone un NSArray "iconViews"; con propagacion KVC de coleccion
// [iconViews setValue:val forKeyPath:kp] Foundation itera INTERNAMENTE sobre
// cada SBIconView en UNA llamada por lista, en vez de ~N round-trips por icono.
// Solo ejecuta NSArray/KVC ya firmados por Apple: SIN inyeccion de codigo, SIN
// bypass de PAC. Los numeros se arman como NSDecimalNumber desde texto para no
// pasar un double por registro FP (que el motor no soporta).
// =====================================================================

// NSDecimalNumber a partir de un double (via texto, sin argumento FP).
static uint64_t mt_num_from_double(double v)
{
    char buf[40];
    snprintf(buf, sizeof(buf), "%.5f", v);
    uint64_t txt = r_cfstr(buf);
    uint64_t cls = r_class("NSDecimalNumber");
    return (txt && cls) ? r_msg2_main(cls, "decimalNumberWithString:", txt, 0, 0, 0) : 0;
}

// Lado (px) de un icon image view cualquiera, para radios "auto". 0 si no hay.
static double mt_probe_icon_side(void)
{
    static uint64_t plists[64];
    int nLists = mt_home_list_views(plists, 64);
    uint64_t iconViewCls = r_class("SBIconView");
    static uint64_t picons[256];
    for (int l = 0; l < nLists; l++) {
        int ni = sb_collect_views_main(plists[l], iconViewCls, picons, 256);
        for (int i = 0; i < ni; i++) {
            uint64_t iiv = mt_icon_image_view(picons[i]);
            if (!iiv || !r_responds_main(iiv, "layer")) continue;
            uint64_t layer = r_msg2_main(iiv, "layer", 0, 0, 0, 0);
            if (!r_is_objc_ptr(layer)) continue;
            struct { double x, y, w, h; } bn = {0};
            if (r_msg2_main_struct_ret(layer, "bounds", &bn, sizeof(bn),
                                       NULL, 0, NULL, 0, NULL, 0, NULL, 0) && bn.w > 0.0)
                return bn.w;
        }
    }
    return 0.0;
}

// Aplica cada par (keyPath, valueObj) a TODOS los icon views del Home + dock en
// una sola pasada (recolecta las listas una vez). Devuelve el numero de listas
// aplicadas, o -1 si no se pudo (el llamador cae al camino por-icono con respiro).
static int mt_bulk_apply(const char **keyPaths, const uint64_t *values, int nPairs)
{
    if (nPairs <= 0 || nPairs > 8) return -1;
    uint64_t kps[8];
    for (int p = 0; p < nPairs; p++) {
        if (!values[p]) return -1;              // CGColor no es "objc ptr": solo exijo != 0
        kps[p] = r_cfstr(keyPaths[p]);
        if (!kps[p]) return -1;
    }
    static uint64_t lists[64];
    int nLists = mt_home_list_views(lists, 64);
    uint64_t rootView = mt_root_folder_view();
    uint64_t dock = r_is_objc_ptr(rootView) && r_responds_main(rootView, "dockListView")
        ? r_msg2_main(rootView, "dockListView", 0, 0, 0, 0) : 0;
    if (r_is_objc_ptr(dock) && nLists < 64) lists[nLists++] = dock;
    if (nLists <= 0) return -1;

    int hit = 0;
    for (int l = 0; l < nLists; l++) {
        uint64_t arr = 0;
        if (r_responds_main(lists[l], "iconViews"))
            arr = r_msg2_main(lists[l], "iconViews", 0, 0, 0, 0);
        if (!r_is_objc_ptr(arr) && r_responds_main(lists[l], "visibleIconViews"))
            arr = r_msg2_main(lists[l], "visibleIconViews", 0, 0, 0, 0);
        if (!r_is_objc_ptr(arr)) continue;
        bool any = false;
        for (int p = 0; p < nPairs; p++) {
            r_msg2_main(arr, "setValue:forKeyPath:", values[p], kps[p], 0, 0);
            if (r_last_main_ok()) any = true;
        }
        if (any) hit++;
    }
    return hit > 0 ? hit : -1;
}

// Atajo: un solo par (keyPath, numero-double) en bulk.
static int mt_bulk_set_number(double value, const char *keyPath)
{
    uint64_t num = mt_num_from_double(value);
    if (!num) return -1;
    const char *kps[1] = { keyPath };
    const uint64_t vals[1] = { num };
    return mt_bulk_apply(kps, vals, 1);
}

bool mytweaks_round_icons_in_session(double radius)
{
    // Via rapida (KVC, dentro de SpringBoard): radio + recorte en una pasada.
    double rad = radius;
    if (rad <= 0.0) {   // auto: ~22.5% del lado de un icono
        double side = mt_probe_icon_side();
        rad = side > 0.0 ? side * 0.225 : 15.0;
    }
    uint64_t rNum = mt_num_from_double(rad);
    uint64_t yes  = mt_num_from_double(1.0);
    if (rNum && yes) {
        const char *kps[2] = { "_iconImageView.layer.cornerRadius",
                               "_iconImageView.layer.masksToBounds" };
        const uint64_t vals[2] = { rNum, yes };
        int bulk = mt_bulk_apply(kps, vals, 2);
        if (bulk > 0) {
            log_user("[MYTWEAKS] iconos redondos (via rapida KVC): %d listas, radio %.1f.\n", bulk, rad);
            return true;
        }
    }

    // Fallback por-icono (con respiro).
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
            mt_breathe(total);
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
            mt_breathe(total);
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

// #####################################################################
// #   TANDA BETA 8: VIDRIO LIQUIDO + TEMAS DE ICONOS + BARRA + EXTRAS  #
// #   Todas one-shot en vivo, revierten con un respring. Grounded en   #
// #   sb_materials.m / themer.m / sbcustomizer.m / nicebarlite.m /     #
// #   darksword_tweaks.m (ver comentarios por funcion).                #
// #####################################################################

#define MT_OVERLAY_TAG 0x6D746F76   // 'mtov' - marca de los overlays de tema

static void mt_cfrelease(uint64_t cf)
{
    if (cf) r_dlsym_call(R_TIMEOUT, "CFRelease", cf, 0, 0, 0, 0, 0, 0, 0);
}

// backgroundView del dock (cualquier clase). 0 si no hay.
static uint64_t mt_dock_bg_view(void)
{
    uint64_t rootView = mt_root_folder_view();
    uint64_t dock = r_is_objc_ptr(rootView) && r_responds_main(rootView, "dockView")
        ? r_msg2_main(rootView, "dockView", 0, 0, 0, 0) : 0;
    uint64_t bg = r_is_objc_ptr(dock) && r_responds_main(dock, "backgroundView")
        ? r_msg2_main(dock, "backgroundView", 0, 0, 0, 0) : 0;
    return r_is_objc_ptr(bg) ? bg : 0;
}

// backgroundView del dock sólo si es MTMaterialView (para tocar el vidrio).
// Molde: sbmat_dock_material_view (sb_materials.m:277-285).
static uint64_t mt_dock_material_view(void)
{
    uint64_t bg = mt_dock_bg_view();
    if (!bg) return 0;
    uint64_t mt = r_class("MTMaterialView");
    if (mt && !(r_msg2_main(bg, "isKindOfClass:", mt, 0, 0, 0) & 0xff)) return 0;
    return bg;
}

// Todas las SBIconView del Home + dock, en out[]. Devuelve cuántas.
static int mt_all_icon_views(uint64_t *out, int cap)
{
    static uint64_t lists[64];
    int nLists = mt_home_list_views(lists, 64);
    uint64_t rootView = mt_root_folder_view();
    uint64_t dock = r_is_objc_ptr(rootView) && r_responds_main(rootView, "dockListView")
        ? r_msg2_main(rootView, "dockListView", 0, 0, 0, 0) : 0;
    if (r_is_objc_ptr(dock) && nLists < 64) lists[nLists++] = dock;
    uint64_t cls = r_class("SBIconView");
    int total = 0;
    for (int l = 0; l < nLists && total < cap; l++)
        total += sb_collect_views_main(lists[l], cls, out + total, cap - total);
    return total;
}

// Respiro para SpringBoard: cada MT_BREATHE_EVERY iconos devuelve el hilo
// principal ~un frame para que la UI responda (ir al home, scrollear) mientras
// el tweak aplica progresivamente, en vez de retener SpringBoard hasta el final.
// El pump del motor solo cede el run loop cuando la cola de comandos esta
// inactiva; un loop de comandos pegados nunca la deja inactiva, por eso cedemos
// explicitamente, como darksword_tweaks.m:2252 / carplay_siri.m:110. Compromiso:
// entre respiros SpringBoard puede cambiar; si navegas fuerte justo mientras
// aplica, hay un riesgo bajo de respring (recuperable). Sin esto queda 100%
// bloqueado hasta terminar.
#define MT_BREATHE_EVERY 8
static void mt_breathe(int processed)
{
    if (processed > 0 && (processed % MT_BREATHE_EVERY) == 0)
        remote_call_run_main_loop(16);   // ~1 frame a SpringBoard
}

// Quita overlays de tema que hayamos puesto antes (idempotencia al re-aplicar).
static void mt_remove_overlays(uint64_t iiv)
{
    if (!r_is_objc_ptr(iiv) || !r_responds_main(iiv, "subviews")) return;
    uint64_t subs = r_msg2_main_retained(iiv, "subviews");
    if (!r_is_objc_ptr(subs)) return;
    static uint64_t arr[64];
    int n = r_array_items_of_class(subs, 0, arr, 64);
    for (int i = 0; i < n; i++) {
        if (r_msg2_main(arr[i], "tag", 0, 0, 0, 0) == (uint64_t)MT_OVERLAY_TAG)
            r_msg2_main(arr[i], "removeFromSuperview", 0, 0, 0, 0);
    }
    r_release(subs);
}

// Superpone una UIView de color (RGBA) recortada a la forma del icono sobre su
// _iconImageView. userInteractionEnabled=NO => los taps pasan. Molde del overlay
// como subview: themer.m:941-963.
//
// Optimizado para el modo lote: el color (col) y el tamaño del icono (sz) se
// calculan UNA sola vez en el llamador y se pasan aqui, en vez de por icono.
// Los iconos de la pantalla de inicio son todos del mismo tamano y todos los
// _iconImageView responden a layer/addSubview, asi que se evitan la creacion
// de color, la lectura de bounds y los chequeos "responds" por icono. Eso baja
// de ~18 a ~12 round-trips RemoteCall por icono, que es lo que bloquea el hilo
// principal de SpringBoard mientras corre.
static bool mt_tint_overlay_on_image(uint64_t iiv, uint64_t col, double sz)
{
    if (!iiv) return false;
    if (sz <= 0.0) sz = 60.0;
    mt_remove_overlays(iiv);
    uint64_t ov = r_msg2_main(r_class("UIView"), "new", 0, 0, 0, 0);
    if (!r_is_objc_ptr(ov)) return false;
    double rect[4] = { 0.0, 0.0, sz, sz };
    r_msg2_main_raw(ov, "setFrame:", rect, sizeof(rect), NULL, 0, NULL, 0, NULL, 0);
    if (col) r_msg2_main(ov, "setBackgroundColor:", col, 0, 0, 0);
    r_msg2_main(ov, "setUserInteractionEnabled:", 0, 0, 0, 0);
    r_msg2_main(ov, "setAutoresizingMask:", 18, 0, 0, 0);   // W|H flexibles
    r_msg2_main(ov, "setTag:", (uint64_t)MT_OVERLAY_TAG, 0, 0, 0);
    uint64_t ovl = r_msg2_main(ov, "layer", 0, 0, 0, 0);
    if (r_is_objc_ptr(ovl)) {
        double rad = sz * 0.225;
        r_msg2_main_raw(ovl, "setCornerRadius:", &rad, sizeof(rad), NULL, 0, NULL, 0, NULL, 0);
        r_msg2_main(ovl, "setMasksToBounds:", 1, 0, 0, 0);
    }
    r_msg2_main(iiv, "addSubview:", ov, 0, 0, 0);
    bool ok = r_last_main_ok();
    r_msg2_main(ov, "release", 0, 0, 0, 0);   // el superview lo retiene
    return ok;
}

// Lee el tamano (lado) de un _iconImageView una vez, para reusarlo en todo el
// lote. Los iconos de inicio son uniformes, asi que una sola lectura basta.
static double mt_icon_side(uint64_t iiv)
{
    if (!r_is_objc_ptr(iiv)) return 60.0;
    uint64_t layer = r_msg2_main(iiv, "layer", 0, 0, 0, 0);
    if (!r_is_objc_ptr(layer)) return 60.0;
    struct { double x, y, w, h; } bnd = {0};
    if (r_msg2_main_struct_ret(layer, "bounds", &bnd, sizeof(bnd),
                               NULL, 0, NULL, 0, NULL, 0, NULL, 0) && bnd.w > 0.0)
        return bnd.w;
    return 60.0;
}

// ---------------------------------------------------------------------
// VIDRIO LIQUIDO
// ---------------------------------------------------------------------

// 8. Cristal Vibrante del Dock: swap de receta dockLight<->dockDark en vivo.
//    Molde exacto del reload: sb_materials.m:303-325.
bool mytweaks_glass_recipe_swap_in_session(bool forceLight)
{
    uint64_t mv = mt_dock_material_view();
    if (!mv) { log_user("[MYTWEAKS] receta: el dock no usa MTMaterialView.\n"); return false; }
    uint64_t layer = r_msg2_main(mv, "layer", 0, 0, 0, 0);
    if (!r_is_objc_ptr(layer) || !r_responds_main(layer, "setRecipeName:")) {
        log_user("[MYTWEAKS] receta: la capa no acepta setRecipeName:.\n"); return false;
    }
    uint64_t str = r_cfstr(forceLight ? "dockLight" : "dockDark");
    r_msg2_main(layer, "setRecipeName:", str, 0, 0, 0);
    if (r_responds_main(layer, "_updateForChangeInRecipeAndConfiguration"))
        r_msg2_main(layer, "_updateForChangeInRecipeAndConfiguration", 0, 0, 0, 0);
    double one = 1.0;
    if (r_responds_main(mv, "setWeighting:"))
        r_msg2_main_raw(mv, "setWeighting:", &one, sizeof(one), NULL, 0, NULL, 0, NULL, 0);
    if (r_responds_main(layer, "setWeighting:"))
        r_msg2_main_raw(layer, "setWeighting:", &one, sizeof(one), NULL, 0, NULL, 0, NULL, 0);
    if (r_responds_main(layer, "_setNeedsConfiguring"))
        r_msg2_main(layer, "_setNeedsConfiguring", 0, 0, 0, 0);
    r_msg2_main(layer, "layoutIfNeeded", 0, 0, 0, 0);
    bool ok = r_last_main_ok();
    mt_cfrelease(str);
    log_user("[MYTWEAKS] receta dock -> %s ok=%d.\n", forceLight ? "dockLight" : "dockDark", ok);
    return ok;
}

// 9. Vidrio Liquido Pro: tiñe el cristal vivo del dock sin aplanarlo.
//    Molde: setBackgroundColor: sobre la MTMaterialLayer (sb_materials.m:329).
bool mytweaks_glass_dock_tint_in_session(double r, double g, double b, double a)
{
    uint64_t mv = mt_dock_material_view();
    if (!mv) { log_user("[MYTWEAKS] vidrio dock: sin MTMaterialView.\n"); return false; }
    uint64_t layer = r_msg2_main(mv, "layer", 0, 0, 0, 0);
    if (!r_is_objc_ptr(layer)) return false;
    uint64_t col = mt_make_color(r, g, b, a);
    uint64_t cg = col ? r_msg2_main(col, "CGColor", 0, 0, 0, 0) : 0;
    if (cg) r_msg2_main(layer, "setBackgroundColor:", cg, 0, 0, 0);
    if (r_responds_main(layer, "_setNeedsConfiguring"))
        r_msg2_main(layer, "_setNeedsConfiguring", 0, 0, 0, 0);
    r_msg2_main(layer, "layoutIfNeeded", 0, 0, 0, 0);
    bool ok = r_last_main_ok();
    log_user("[MYTWEAKS] vidrio dock tenido ok=%d.\n", ok);
    return ok;
}

// 10. Vidrio en Carpetas: mismo tinte en el material de fondo de cada carpeta.
//     Molde del walk de carpetas: sb_materials.m:362-395.
bool mytweaks_glass_folders_tint_in_session(double r, double g, double b, double a)
{
    static uint64_t icons[256];
    int n = mt_all_icon_views(icons, 256);
    if (n <= 0) { log_user("[MYTWEAKS] vidrio carpetas: sin iconos.\n"); return false; }
    uint64_t col = mt_make_color(r, g, b, a);
    uint64_t cg = col ? r_msg2_main(col, "CGColor", 0, 0, 0, 0) : 0;
    uint64_t folderCls = r_class("SBFolderIconImageView"), matCls = r_class("MTMaterialView");
    int folders = 0, done = 0;
    for (int i = 0; i < n; i++) {
        mt_breathe(i);
        uint64_t image = r_ivar_value(icons[i], "_iconImageView");
        if (!r_is_objc_ptr(image) || !(folderCls && (r_msg2_main(image, "isKindOfClass:", folderCls, 0, 0, 0) & 0xff)))
            continue;
        folders++;
        uint64_t bg = r_ivar_value(image, "_backgroundView");
        if (!r_is_objc_ptr(bg) || !(matCls && (r_msg2_main(bg, "isKindOfClass:", matCls, 0, 0, 0) & 0xff)))
            continue;
        uint64_t layer = r_msg2_main(bg, "layer", 0, 0, 0, 0);
        if (!r_is_objc_ptr(layer)) continue;
        if (cg) r_msg2_main(layer, "setBackgroundColor:", cg, 0, 0, 0);
        if (r_responds_main(layer, "_setNeedsConfiguring"))
            r_msg2_main(layer, "_setNeedsConfiguring", 0, 0, 0, 0);
        r_msg2_main(layer, "layoutIfNeeded", 0, 0, 0, 0);
        if (r_last_main_ok()) done++;
    }
    log_user("[MYTWEAKS] vidrio carpetas: %d tenidas de %d carpetas (%d iconos).\n", done, folders, n);
    return done > 0;
}

// ---------------------------------------------------------------------
// TEMAS DE ICONOS (procedurales, sin pack externo)
// ---------------------------------------------------------------------

// 11+12. Overlay de color sobre cada icono. Oscuro: negro; Monocromo: gris.
bool mytweaks_icons_tint_overlay_in_session(double r, double g, double b, double a)
{
    static uint64_t icons[256];
    int n = mt_all_icon_views(icons, 256);
    if (n <= 0) { log_user("[MYTWEAKS] overlay: sin iconos.\n"); return false; }
    if (a < 0) a = 0; if (a > 1) a = 1;
    // Color y tamano una sola vez (no por icono): corta cientos de round-trips.
    uint64_t col = mt_make_color(r, g, b, a);
    double sz = 0.0;
    int done = 0;
    for (int i = 0; i < n; i++) {
        mt_breathe(i);
        uint64_t iiv = mt_icon_image_view(icons[i]);
        if (!iiv) continue;
        if (sz <= 0.0) sz = mt_icon_side(iiv);   // tamano leido del primer icono
        if (mt_tint_overlay_on_image(iiv, col, sz)) done++;
    }
    log_user("[MYTWEAKS] overlay de tema: %d/%d iconos (rgba %.2f,%.2f,%.2f,%.2f).\n", done, n, r, g, b, a);
    return done > 0;
}

// 13. Marco Uniforme: borde + radio parejo en cada icono. CALayer publico.
bool mytweaks_icons_frame_in_session(double width, double r, double g, double b, double a, double radius)
{
    uint64_t col = mt_make_color(r, g, b, a);
    uint64_t cg = col ? r_msg2_main(col, "CGColor", 0, 0, 0, 0) : 0;

    // Via rapida (KVC): ancho + radio + recorte + color de borde en una pasada.
    double rad = radius;
    if (rad <= 0.0) {
        double side = mt_probe_icon_side();
        rad = side > 0.0 ? side * 0.225 : 14.0;
    }
    uint64_t wNum = mt_num_from_double(width);
    uint64_t rNum = mt_num_from_double(rad);
    uint64_t yes  = mt_num_from_double(1.0);
    if (cg && wNum && rNum && yes) {
        const char *kps[4] = { "_iconImageView.layer.borderWidth",
                               "_iconImageView.layer.cornerRadius",
                               "_iconImageView.layer.masksToBounds",
                               "_iconImageView.layer.borderColor" };
        const uint64_t vals[4] = { wNum, rNum, yes, cg };
        int bulk = mt_bulk_apply(kps, vals, 4);
        if (bulk > 0) {
            log_user("[MYTWEAKS] marco (via rapida KVC): %d listas, ancho %.1f.\n", bulk, width);
            return true;
        }
    }

    // Fallback por-icono (con respiro).
    static uint64_t icons[256];
    int n = mt_all_icon_views(icons, 256);
    if (n <= 0) { log_user("[MYTWEAKS] marco: sin iconos.\n"); return false; }
    int done = 0;
    for (int i = 0; i < n; i++) {
        mt_breathe(i);
        uint64_t iiv = mt_icon_image_view(icons[i]);
        if (!iiv || !r_responds_main(iiv, "layer")) continue;
        uint64_t layer = r_msg2_main(iiv, "layer", 0, 0, 0, 0);
        if (!r_is_objc_ptr(layer)) continue;
        double rad = radius;
        if (rad <= 0.0) {
            struct { double x, y, w, h; } bn = {0};
            if (r_msg2_main_struct_ret(layer, "bounds", &bn, sizeof(bn),
                                       NULL, 0, NULL, 0, NULL, 0, NULL, 0) && bn.w > 0.0)
                rad = bn.w * 0.225;
            else rad = 14.0;
        }
        r_msg2_main_raw(layer, "setCornerRadius:", &rad, sizeof(rad), NULL, 0, NULL, 0, NULL, 0);
        r_msg2_main(layer, "setMasksToBounds:", 1, 0, 0, 0);
        r_msg2_main_raw(layer, "setBorderWidth:", &width, sizeof(width), NULL, 0, NULL, 0, NULL, 0);
        if (cg) r_msg2_main(layer, "setBorderColor:", cg, 0, 0, 0);
        if (r_last_main_ok()) done++;
    }
    log_user("[MYTWEAKS] marco: %d/%d iconos (ancho %.1f).\n", done, n, width);
    return done > 0;
}

// 14. Iconos Fantasma: opacidad fija del _iconImageView.
bool mytweaks_icons_ghost_in_session(double opacity)
{
    if (opacity < 0) opacity = 0; if (opacity > 1) opacity = 1;
    // Via rapida: el loop corre dentro de SpringBoard (KVC). Instantaneo, sin
    // congelar. Si no aplica, cae al camino por-icono con respiro.
    int bulk = mt_bulk_set_number(opacity, "_iconImageView.alpha");
    if (bulk > 0) {
        log_user("[MYTWEAKS] fantasma (via rapida KVC): %d listas a %.2f.\n", bulk, opacity);
        return true;
    }
    static uint64_t icons[256];
    int n = mt_all_icon_views(icons, 256);
    if (n <= 0) { log_user("[MYTWEAKS] fantasma: sin iconos.\n"); return false; }
    int done = 0;
    for (int i = 0; i < n; i++) {
        mt_breathe(i);
        uint64_t iiv = mt_icon_image_view(icons[i]);
        if (!iiv || !r_responds_main(iiv, "setAlpha:")) continue;
        r_msg2_main_raw(iiv, "setAlpha:", &opacity, sizeof(opacity), NULL, 0, NULL, 0, NULL, 0);
        if (r_last_main_ok()) done++;
    }
    log_user("[MYTWEAKS] fantasma (por-icono): %d/%d a %.2f.\n", done, n, opacity);
    return done > 0;
}

// ---------------------------------------------------------------------
// PERSONALIZAR BARRA
// ---------------------------------------------------------------------

// 15. Esquinas del Dock: radio de la capa del fondo del dock.
//     Molde: setCornerRadius: sobre la capa del fondo (nicebarlite.m:1203).
bool mytweaks_dock_corner_radius_in_session(double radius)
{
    uint64_t bg = mt_dock_bg_view();
    if (!bg) { log_user("[MYTWEAKS] dock radio: sin fondo de dock.\n"); return false; }
    uint64_t layer = r_msg2_main(bg, "layer", 0, 0, 0, 0);
    if (!r_is_objc_ptr(layer)) return false;
    if (radius < 0) radius = 0;
    r_msg2_main_raw(layer, "setCornerRadius:", &radius, sizeof(radius), NULL, 0, NULL, 0, NULL, 0);
    r_msg2_main(layer, "setMasksToBounds:", 1, 0, 0, 0);
    bool ok = r_last_main_ok();
    log_user("[MYTWEAKS] dock radio=%.1f ok=%d.\n", radius, ok);
    return ok;
}

// 16. Color de Puntos de Pagina (experimental). Molde del acceso a los puntos:
//     rootView -> scrollAccessoryView -> _pageIndicatorsView (darksword_tweaks.m:1364-1369).
bool mytweaks_page_dots_color_in_session(double r, double g, double b, double a)
{
    uint64_t rootView = mt_root_folder_view();
    uint64_t accessory = r_is_objc_ptr(rootView) && r_responds_main(rootView, "scrollAccessoryView")
        ? r_msg2_main(rootView, "scrollAccessoryView", 0, 0, 0, 0) : 0;
    uint64_t dots = r_is_objc_ptr(accessory) && r_responds_main(accessory, "_pageIndicatorsView")
        ? r_msg2_main(accessory, "_pageIndicatorsView", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(dots)) { log_user("[MYTWEAKS] puntos: no se hallo el page control en esta version.\n"); return false; }
    uint64_t col = mt_make_color(r, g, b, a);
    int hit = 0;
    if (col && r_responds_main(dots, "setTintColor:")) {
        r_msg2_main(dots, "setTintColor:", col, 0, 0, 0);
        if (r_last_main_ok()) hit++;
    }
    if (col && r_responds_main(dots, "setCurrentPageIndicatorTintColor:"))
        r_msg2_main(dots, "setCurrentPageIndicatorTintColor:", col, 0, 0, 0);
    if (col && r_responds_main(dots, "setPageIndicatorTintColor:"))
        r_msg2_main(dots, "setPageIndicatorTintColor:", col, 0, 0, 0);
    log_user("[MYTWEAKS] puntos de pagina tenidos (hits=%d).\n", hit);
    return hit > 0;
}

// ---------------------------------------------------------------------
// EXTRAS ORIGINALES
// ---------------------------------------------------------------------

// 17. Modo Zen: oculta TODAS las etiquetas + atenua. setLabelHidden:/_updateLabel
//     (sbcustomizer.m:810-824) + setAlpha.
bool mytweaks_zen_mode_in_session(double dim)
{
    static uint64_t icons[256];
    int n = mt_all_icon_views(icons, 256);
    if (n <= 0) { log_user("[MYTWEAKS] zen: sin iconos.\n"); return false; }
    if (dim < 0) dim = 0; if (dim > 1) dim = 1;
    int done = 0;
    for (int i = 0; i < n; i++) {
        mt_breathe(i);
        if (r_responds_main(icons[i], "setLabelHidden:")) {
            r_msg2_main(icons[i], "setLabelHidden:", 1, 0, 0, 0);
            if (r_responds_main(icons[i], "_updateLabel"))
                r_msg2_main(icons[i], "_updateLabel", 0, 0, 0, 0);
        }
        uint64_t iiv = mt_icon_image_view(icons[i]);
        if (iiv && r_responds_main(iiv, "setAlpha:"))
            r_msg2_main_raw(iiv, "setAlpha:", &dim, sizeof(dim), NULL, 0, NULL, 0, NULL, 0);
        done++;
    }
    log_user("[MYTWEAKS] modo zen: %d iconos (sin etiqueta, alpha %.2f).\n", done, dim);
    return done > 0;
}

// 18. Dispersion Aleatoria: rotacion + traslacion sutil por icono.
//     setTransform: con CGAffineTransform 48B, como flip (darksword_layout.m).
bool mytweaks_scatter_in_session(double angAmp, double transAmp)
{
    static uint64_t icons[256];
    int n = mt_all_icon_views(icons, 256);
    if (n <= 0) { log_user("[MYTWEAKS] dispersion: sin iconos.\n"); return false; }
    int done = 0;
    for (int i = 0; i < n; i++) {
        mt_breathe(i);
        if (!r_responds_main(icons[i], "setTransform:")) continue;
        double ang = ((double)arc4random_uniform(2001) / 1000.0 - 1.0) * angAmp;
        double tx  = ((double)arc4random_uniform(2001) / 1000.0 - 1.0) * transAmp;
        double ty  = ((double)arc4random_uniform(2001) / 1000.0 - 1.0) * transAmp;
        double c = cos(ang), s = sin(ang);
        double t[6] = { c, s, -s, c, tx, ty };
        r_msg2_main_raw(icons[i], "setTransform:", t, sizeof(t), NULL, 0, NULL, 0, NULL, 0);
        if (r_last_main_ok()) done++;
    }
    log_user("[MYTWEAKS] dispersion: %d/%d iconos.\n", done, n);
    return done > 0;
}

// =====================================================================
// NUEVOS TWEAKS (via rapida KVC, dentro de SpringBoard)
// =====================================================================

// NSValue con un CGAffineTransform, para setear "transform" en bulk.
// La estructura de 48 B (6 CGFloat) se pasa indirecta (por puntero) en arm64,
// que es justo lo que hace r_msg2_main_raw.
static uint64_t mt_transform_value(const double t[6])
{
    uint64_t cls = r_class("NSValue");
    if (!cls) return 0;
    return r_msg2_main_raw(cls, "valueWithCGAffineTransform:", t, sizeof(double) * 6,
                           NULL, 0, NULL, 0, NULL, 0);
}

// 19. Sombra de Iconos: profundidad suave bajo cada icono. shadowOpacity/Radius/
//     Color sobre la capa del _iconImageView. Requiere masksToBounds=NO.
bool mytweaks_icons_shadow_in_session(double opacity, double radius,
                                      double r, double g, double b)
{
    if (opacity < 0) opacity = 0; if (opacity > 1) opacity = 1;
    if (radius < 0) radius = 0;
    uint64_t col = mt_make_color(r, g, b, 1.0);
    uint64_t cg  = col ? r_msg2_main(col, "CGColor", 0, 0, 0, 0) : 0;
    uint64_t oNum = mt_num_from_double(opacity);
    uint64_t rNum = mt_num_from_double(radius);
    uint64_t no   = mt_num_from_double(0.0);
    if (cg && oNum && rNum && no) {
        const char *kps[4] = { "_iconImageView.layer.masksToBounds",
                               "_iconImageView.layer.shadowColor",
                               "_iconImageView.layer.shadowOpacity",
                               "_iconImageView.layer.shadowRadius" };
        const uint64_t vals[4] = { no, cg, oNum, rNum };
        int bulk = mt_bulk_apply(kps, vals, 4);
        if (bulk > 0) {
            log_user("[MYTWEAKS] sombra (via rapida KVC): %d listas, op %.2f r %.1f.\n",
                     bulk, opacity, radius);
            return true;
        }
    }
    log_user("[MYTWEAKS] sombra: via rapida no aplico.\n");
    return false;
}

// 20. Inclinar Iconos: rotacion uniforme (grados) de todos los iconos.
bool mytweaks_tilt_in_session(double degrees)
{
    double ang = degrees * M_PI / 180.0;
    double c = cos(ang), s = sin(ang);
    double t[6] = { c, s, -s, c, 0.0, 0.0 };
    uint64_t v = mt_transform_value(t);
    if (!v) { log_user("[MYTWEAKS] inclinar: sin NSValue.\n"); return false; }
    const char *kps[1] = { "transform" };
    const uint64_t vals[1] = { v };
    int bulk = mt_bulk_apply(kps, vals, 1);
    log_user("[MYTWEAKS] inclinar (via rapida KVC): %d listas, %.1f grados.\n",
             bulk > 0 ? bulk : 0, degrees);
    return bulk > 0;
}

// 21. Escalar Iconos: escala uniforme (factor) de todos los iconos.
bool mytweaks_scale_in_session(double factor)
{
    if (factor < 0.2) factor = 0.2; if (factor > 2.0) factor = 2.0;
    double t[6] = { factor, 0.0, 0.0, factor, 0.0, 0.0 };
    uint64_t v = mt_transform_value(t);
    if (!v) { log_user("[MYTWEAKS] escala: sin NSValue.\n"); return false; }
    const char *kps[1] = { "transform" };
    const uint64_t vals[1] = { v };
    int bulk = mt_bulk_apply(kps, vals, 1);
    log_user("[MYTWEAKS] escala (via rapida KVC): %d listas, x%.2f.\n",
             bulk > 0 ? bulk : 0, factor);
    return bulk > 0;
}

// 22. Restaurar Todo: devuelve los iconos a su estado normal SIN reiniciar.
//     alpha=1, sin radio/recorte/borde/sombra, transform identidad, etiquetas
//     visibles, y quita los overlays de tema que hayamos puesto. El "deshacer"
//     que evita tener que reiniciar el equipo.
bool mytweaks_reset_all_in_session(void)
{
    uint64_t one  = mt_num_from_double(1.0);
    uint64_t zero = mt_num_from_double(0.0);
    double idt[6] = { 1.0, 0.0, 0.0, 1.0, 0.0, 0.0 };
    uint64_t idv = mt_transform_value(idt);
    int bulk = -1;
    if (one && zero && idv) {
        const char *kps[7] = {
            "alpha",                                 // icono completo (Atenuar Todo)
            "_iconImageView.alpha",                  // imagen (Fantasma)
            "_iconImageView.layer.cornerRadius",
            "_iconImageView.layer.masksToBounds",
            "_iconImageView.layer.borderWidth",
            "_iconImageView.layer.shadowOpacity",
            "transform",
        };
        const uint64_t vals[7] = { one, one, zero, zero, zero, zero, idv };
        bulk = mt_bulk_apply(kps, vals, 7);
    }

    // Overlays de tema + etiquetas ocultas: por-icono (con respiro).
    static uint64_t icons[256];
    int n = mt_all_icon_views(icons, 256);
    int done = 0;
    for (int i = 0; i < n; i++) {
        mt_breathe(i);
        uint64_t iiv = mt_icon_image_view(icons[i]);
        if (iiv) {
            mt_remove_overlays(iiv);
            uint64_t lay = r_responds_main(iiv, "layer") ? r_msg2_main(iiv, "layer", 0, 0, 0, 0) : 0;
            if (r_is_objc_ptr(lay)) r_msg2_main(lay, "removeAllAnimations", 0, 0, 0, 0);
        }
        if (r_responds_main(icons[i], "setLabelHidden:")) {
            r_msg2_main(icons[i], "setLabelHidden:", 0, 0, 0, 0);
            if (r_responds_main(icons[i], "_updateLabel"))
                r_msg2_main(icons[i], "_updateLabel", 0, 0, 0, 0);
        }
        uint64_t lbl = mt_icon_label_view(icons[i]);   // deshacer Atenuar Etiquetas
        if (lbl && r_responds_main(lbl, "setAlpha:")) {
            double one_d = 1.0;
            r_msg2_main_raw(lbl, "setAlpha:", &one_d, sizeof(one_d), NULL, 0, NULL, 0, NULL, 0);
        }
        done++;
    }
    log_user("[MYTWEAKS] restaurar: bulk=%d, %d iconos limpiados.\n", bulk, n);
    return (bulk > 0) || (done > 0);
}

// 23. Atenuar Todo: baja la opacidad del icono COMPLETO (imagen + etiqueta).
//     A diferencia de Fantasma (solo la imagen), aqui se ve apagado todo.
bool mytweaks_icons_dim_in_session(double alpha)
{
    if (alpha < 0) alpha = 0; if (alpha > 1) alpha = 1;
    int bulk = mt_bulk_set_number(alpha, "alpha");
    if (bulk > 0) {
        log_user("[MYTWEAKS] atenuar todo (KVC): %d listas a %.2f.\n", bulk, alpha);
        return true;
    }
    log_user("[MYTWEAKS] atenuar todo: no aplico.\n");
    return false;
}

// =====================================================================
// TWEAKS NO-ICONO (dock y puntos de pagina)
// =====================================================================

// Accesor compartido de los puntos de pagina.
static uint64_t mt_page_dots_view(void)
{
    uint64_t rootView = mt_root_folder_view();
    uint64_t accessory = r_is_objc_ptr(rootView) && r_responds_main(rootView, "scrollAccessoryView")
        ? r_msg2_main(rootView, "scrollAccessoryView", 0, 0, 0, 0) : 0;
    uint64_t dots = r_is_objc_ptr(accessory) && r_responds_main(accessory, "_pageIndicatorsView")
        ? r_msg2_main(accessory, "_pageIndicatorsView", 0, 0, 0, 0) : 0;
    return r_is_objc_ptr(dots) ? dots : 0;
}

// 24. Opacidad del Dock: alpha del fondo del dock (0=flotante, 1=normal).
bool mytweaks_dock_opacity_in_session(double alpha)
{
    uint64_t bg = mt_dock_bg_view();
    if (!bg) { log_user("[MYTWEAKS] dock opacidad: sin fondo de dock.\n"); return false; }
    if (alpha < 0) alpha = 0; if (alpha > 1) alpha = 1;
    r_msg2_main_raw(bg, "setAlpha:", &alpha, sizeof(alpha), NULL, 0, NULL, 0, NULL, 0);
    bool ok = r_last_main_ok();
    log_user("[MYTWEAKS] dock opacidad=%.2f ok=%d.\n", alpha, ok);
    return ok;
}

// 25. Borde del Dock: contorno de color en el fondo del dock.
bool mytweaks_dock_border_in_session(double width, double r, double g, double b, double a)
{
    uint64_t bg = mt_dock_bg_view();
    if (!bg) { log_user("[MYTWEAKS] dock borde: sin fondo.\n"); return false; }
    uint64_t layer = r_msg2_main(bg, "layer", 0, 0, 0, 0);
    if (!r_is_objc_ptr(layer)) return false;
    uint64_t col = mt_make_color(r, g, b, a);
    uint64_t cg = col ? r_msg2_main(col, "CGColor", 0, 0, 0, 0) : 0;
    if (width < 0) width = 0;
    r_msg2_main_raw(layer, "setBorderWidth:", &width, sizeof(width), NULL, 0, NULL, 0, NULL, 0);
    if (cg) r_msg2_main(layer, "setBorderColor:", cg, 0, 0, 0);
    bool ok = r_last_main_ok();
    log_user("[MYTWEAKS] dock borde ancho=%.1f ok=%d.\n", width, ok);
    return ok;
}

// 26. Sombra del Dock: profundidad bajo el fondo del dock. shadowOpacity es
//     float -> se setea por KVC (NSNumber) para no pasar FP por registro.
bool mytweaks_dock_shadow_in_session(double opacity, double radius)
{
    uint64_t bg = mt_dock_bg_view();
    if (!bg) { log_user("[MYTWEAKS] dock sombra: sin fondo.\n"); return false; }
    uint64_t layer = r_msg2_main(bg, "layer", 0, 0, 0, 0);
    if (!r_is_objc_ptr(layer)) return false;
    if (opacity < 0) opacity = 0; if (opacity > 1) opacity = 1;
    if (radius < 0) radius = 0;
    uint64_t nOp = mt_num_from_double(opacity);
    uint64_t nR  = mt_num_from_double(radius);
    uint64_t nNo = mt_num_from_double(0.0);
    uint64_t kOp = r_cfstr("shadowOpacity");
    uint64_t kR  = r_cfstr("shadowRadius");
    uint64_t kM  = r_cfstr("masksToBounds");
    if (nNo && kM) r_msg2_main(layer, "setValue:forKey:", nNo, kM, 0, 0);   // ver sombra
    if (nOp && kOp) r_msg2_main(layer, "setValue:forKey:", nOp, kOp, 0, 0);
    if (nR && kR)  r_msg2_main(layer, "setValue:forKey:", nR, kR, 0, 0);
    bool ok = r_last_main_ok();
    log_user("[MYTWEAKS] dock sombra op=%.2f r=%.1f ok=%d.\n", opacity, radius, ok);
    return ok;
}

// 27. Ocultar Puntos de Pagina (alpha 0 del _pageIndicatorsView).
bool mytweaks_page_dots_hide_in_session(void)
{
    uint64_t dots = mt_page_dots_view();
    if (!dots) { log_user("[MYTWEAKS] ocultar puntos: no hallados.\n"); return false; }
    double z = 0.0;
    if (r_responds_main(dots, "setAlpha:"))
        r_msg2_main_raw(dots, "setAlpha:", &z, sizeof(z), NULL, 0, NULL, 0, NULL, 0);
    bool ok = r_last_main_ok();
    log_user("[MYTWEAKS] puntos ocultos ok=%d.\n", ok);
    return ok;
}

// 28. Escalar Puntos de Pagina (transform uniforme).
bool mytweaks_page_dots_scale_in_session(double factor)
{
    uint64_t dots = mt_page_dots_view();
    if (!dots || !r_responds_main(dots, "setTransform:")) {
        log_user("[MYTWEAKS] escalar puntos: no se puede.\n");
        return false;
    }
    if (factor < 0.3) factor = 0.3; if (factor > 3.0) factor = 3.0;
    double t[6] = { factor, 0.0, 0.0, factor, 0.0, 0.0 };
    r_msg2_main_raw(dots, "setTransform:", t, sizeof(t), NULL, 0, NULL, 0, NULL, 0);
    bool ok = r_last_main_ok();
    log_user("[MYTWEAKS] puntos escala x%.2f ok=%d.\n", factor, ok);
    return ok;
}

// =====================================================================
// EFECTOS VIVOS (CABasicAnimation sobre las capas de iconos). Molde:
// mt_breath_anim / mt_apply_breathing. Se quitan con Restaurar Todo
// (removeAllAnimations) o un respring.
// =====================================================================

// Constructor general de CABasicAnimation infinita. retain(+1) para sobrevivir
// entre llamadas. additive: delta sobre el valor actual; autoreverse: ida/vuelta;
// linear: timing lineal (para giros constantes) vs easeInEaseOut.
static uint64_t mt_make_anim(const char *keyPath, double from, double to, double dur,
                             bool autoreverse, bool additive, bool linear)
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
    r_msg2_main(anim, "setAutoreverses:", autoreverse ? 1 : 0, 0, 0, 0);
    r_msg2_main(anim, "setAdditive:", additive ? 1 : 0, 0, 0, 0);
    uint64_t tf = r_msg2_main(r_class("CAMediaTimingFunction"), "functionWithName:",
                              r_cfstr(linear ? "linear" : "easeInEaseOut"), 0, 0, 0);
    if (r_is_objc_ptr(tf)) r_msg2_main(anim, "setTimingFunction:", tf, 0, 0, 0);
    return anim;
}

// Agrega 'anim' a la _iconImageView.layer de cada icono. Si timeOffsetStep!=0,
// desfasa cada icono (addAnimation copia el estado actual) -> efecto de ola.
static bool mt_apply_anim_all(uint64_t anim, const char *key, double timeOffsetStep)
{
    if (!anim) { log_user("[MYTWEAKS] efecto: no se pudo crear la animacion.\n"); return false; }
    static uint64_t lists[64];
    int nLists = mt_home_list_views(lists, 64);
    uint64_t rootView = mt_root_folder_view();
    uint64_t dock = r_is_objc_ptr(rootView) && r_responds_main(rootView, "dockListView")
        ? r_msg2_main(rootView, "dockListView", 0, 0, 0, 0) : 0;
    if (r_is_objc_ptr(dock) && nLists < 64) lists[nLists++] = dock;
    if (nLists <= 0) { log_user("[MYTWEAKS] efecto: sin listas.\n"); return false; }

    uint64_t kKey = r_cfstr(key);
    uint64_t iconViewCls = r_class("SBIconView");
    static uint64_t icons[256];
    int total = 0, done = 0;
    for (int l = 0; l < nLists; l++) {
        int ni = sb_collect_views_main(lists[l], iconViewCls, icons, 256);
        for (int i = 0; i < ni; i++) {
            total++;
            mt_breathe(total);
            uint64_t iiv = mt_icon_image_view(icons[i]);
            if (!iiv || !r_responds_main(iiv, "layer")) continue;
            uint64_t layer = r_msg2_main(iiv, "layer", 0, 0, 0, 0);
            if (!r_is_objc_ptr(layer)) continue;
            if (timeOffsetStep != 0.0) {
                double off = (double)(total % 24) * timeOffsetStep;
                r_msg2_main_raw(anim, "setTimeOffset:", &off, sizeof(off), NULL,0,NULL,0,NULL,0);
            }
            r_msg2_main(layer, "addAnimation:forKey:", anim, kKey, 0, 0);
            if (r_last_main_ok()) done++;
        }
    }
    log_user("[MYTWEAKS] efecto '%s': %d/%d iconos.\n", key, done, total);
    return done > 0;
}

// 29. Girar: rotacion continua infinita de cada icono.
bool mytweaks_spin_in_session(double seconds)
{
    if (seconds < 0.5) seconds = 0.5; if (seconds > 30.0) seconds = 30.0;
    uint64_t a = mt_make_anim("transform.rotation.z", 0.0, 2.0 * M_PI, seconds,
                              false /*no autorev*/, false /*absoluto*/, true /*lineal*/);
    return mt_apply_anim_all(a, "mtSpin", 0.0);
}

// 30. Flotar: cada icono sube y baja suavemente (aditivo, autoreverse).
bool mytweaks_float_in_session(double amplitude, double seconds)
{
    if (amplitude < 1.0) amplitude = 1.0; if (amplitude > 40.0) amplitude = 40.0;
    if (seconds < 0.3) seconds = 0.3; if (seconds > 10.0) seconds = 10.0;
    uint64_t a = mt_make_anim("position.y", 0.0, -amplitude, seconds, true, true, false);
    return mt_apply_anim_all(a, "mtFloat", 0.0);
}

// 31. Bambolear: rotacion ida/vuelta pequena (aditiva).
bool mytweaks_wobble_in_session(double degrees, double seconds)
{
    double rad = degrees * M_PI / 180.0;
    if (seconds < 0.2) seconds = 0.2; if (seconds > 5.0) seconds = 5.0;
    uint64_t a = mt_make_anim("transform.rotation.z", -rad, rad, seconds, true, true, false);
    return mt_apply_anim_all(a, "mtWobble", 0.0);
}

// 32. Pulso: escala ida/vuelta marcada (aditiva).
bool mytweaks_pulse_in_session(double scaleDelta, double seconds)
{
    if (scaleDelta < 0.02) scaleDelta = 0.02; if (scaleDelta > 0.6) scaleDelta = 0.6;
    if (seconds < 0.2) seconds = 0.2; if (seconds > 5.0) seconds = 5.0;
    uint64_t a = mt_make_anim("transform.scale", 0.0, scaleDelta, seconds, true, true, false);
    return mt_apply_anim_all(a, "mtPulse", 0.0);
}

// 33. Ola: flotar con desfase por icono -> recorre el Home en cascada.
bool mytweaks_wave_in_session(double amplitude, double seconds)
{
    if (amplitude < 1.0) amplitude = 1.0; if (amplitude > 40.0) amplitude = 40.0;
    if (seconds < 0.3) seconds = 0.3; if (seconds > 10.0) seconds = 10.0;
    uint64_t a = mt_make_anim("position.y", 0.0, -amplitude, seconds, true, true, false);
    return mt_apply_anim_all(a, "mtWave", seconds / 12.0);
}

// 34. Atenuar Etiquetas (estilo LabelFade de jinsb): baja la opacidad de los
//     nombres bajo los iconos sin ocultarlos del todo. Restaurar Todo lo deshace.
bool mytweaks_labels_fade_in_session(double alpha)
{
    if (alpha < 0) alpha = 0; if (alpha > 1) alpha = 1;
    static uint64_t icons[256];
    int n = mt_all_icon_views(icons, 256);
    if (n <= 0) { log_user("[MYTWEAKS] etiquetas: sin iconos.\n"); return false; }
    int done = 0;
    for (int i = 0; i < n; i++) {
        mt_breathe(i);
        uint64_t lbl = mt_icon_label_view(icons[i]);
        if (!lbl || !r_responds_main(lbl, "setAlpha:")) continue;
        r_msg2_main_raw(lbl, "setAlpha:", &alpha, sizeof(alpha), NULL, 0, NULL, 0, NULL, 0);
        if (r_last_main_ok()) done++;
    }
    log_user("[MYTWEAKS] etiquetas atenuadas: %d/%d a %.2f.\n", done, n, alpha);
    return done > 0;
}
