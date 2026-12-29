//
//  battery_color.m
//  Cyanide
//
//  Finds the SpringBoard status-bar battery view(s), reports their class and
//  color API, and attempts a one-shot recolor to systemRedColor.
//
//  Discovery strategy (device-safe, pure RemoteCall — no vphone bridge):
//    1. Walk every window in every connected UIWindowScene (iOS 16+ scoped
//       -[UIApplication windows] to the active scene, so we enumerate scenes,
//       mirroring rssidisplay.m).
//    2. At each node, cheaply test isKindOfClass against a list of candidate
//       battery class names. Also remember the first WiFi/Cellular signal view
//       we pass (same StatusKitUI item family as the battery) as an anchor.
//    3. If no candidate matched (iOS 27 may have renamed the class), climb from
//       the signal-view anchor to its container and class-name that container's
//       direct children — a tiny, bounded set — to find a "*Battery*" view.
//
//  Color reads happen on the RemoteCall worker thread (immutable reads, like
//  rssidisplay's discovery); every mutation is marshaled to SpringBoard's main
//  thread via r_msg2_main, which UIKit requires.
//

#include "battery_color.h"
#include "remote_objc.h"
#import "../LogTextView.h"

#import <stdint.h>
#import <string.h>
#import <strings.h>
#import <unistd.h>

// Candidate class names for the battery item view across iOS generations.
static const char *const kBatteryClassCandidates[] = {
    "STUIStatusBarBatteryItemView",   // StatusKitUI item view (iOS 17+ guess)
    "STUIStatusBarBatteryView",
    "STUIBatteryView",
    "_UIStatusBarBatteryItemView",    // UIKit-internal (iOS 16 and earlier)
    "_UIBatteryView",
    "UIStatusBarBatteryItemView",
};
static const int kBatteryClassCandidateCount =
    (int)(sizeof(kBatteryClassCandidates) / sizeof(kBatteryClassCandidates[0]));

// Color selectors the battery family may expose. Getters are probed+logged;
// setters that respond get systemRedColor applied.
static const char *const kColorSetters[] = {
    "setBodyColor:", "setPinColor:", "setFillColor:", "setChargingColor:",
    "setBoltColor:", "setColor:", "setActiveColor:", "setInactiveColor:",
    "setTintColor:", "setBatteryFillColor:",
};
static const int kColorSetterCount =
    (int)(sizeof(kColorSetters) / sizeof(kColorSetters[0]));

static const char *const kColorGetters[] = {
    "bodyColor", "pinColor", "fillColor", "chargingColor", "boltColor",
    "color", "activeColor", "inactiveColor", "tintColor", "batteryFillColor",
};
static const int kColorGetterCount =
    (int)(sizeof(kColorGetters) / sizeof(kColorGetters[0]));

#define kBCMaxFound 16
static uint64_t gBCFound[kBCMaxFound];
static int      gBCFoundCount = 0;
static uint64_t gBCAnchorSignal = 0;   // first STUIStatusBar*SignalView seen

// Shape/fill layers we recolor, cached so we can re-assert red over a short
// window (iOS repaints the glyph, so a single set is invisible).
#define kBCMaxLayers 32
static uint64_t gBCLayers[kBCMaxLayers];
static int      gBCLayerCount = 0;

// Cached classes / sels.
static uint64_t gClsUIApplication = 0;
static uint64_t gClsUIWindowScene = 0;
static uint64_t gClsUIColor = 0;
static uint64_t gClsCandidate[kBatteryClassCandidateCount];
static uint64_t gClsWifi = 0;
static uint64_t gClsCell = 0;
static uint64_t gSelIsKindOfClass = 0;
static uint64_t gSelSubviews = 0;
static uint64_t gSelCount = 0;
static uint64_t gSelObjectAtIndex = 0;
static uint64_t gSelSuperview = 0;

static void bc_ensure_classes(void)
{
    if (!gClsUIApplication) gClsUIApplication = r_class("UIApplication");
    if (!gClsUIWindowScene) gClsUIWindowScene = r_class("UIWindowScene");
    if (!gClsUIColor)       gClsUIColor = r_class("UIColor");
    for (int i = 0; i < kBatteryClassCandidateCount; i++) {
        if (!gClsCandidate[i]) gClsCandidate[i] = r_class(kBatteryClassCandidates[i]);
    }
    if (!gClsWifi) gClsWifi = r_class("STUIStatusBarWifiSignalView");
    if (!gClsCell) gClsCell = r_class("STUIStatusBarCellularSignalView");

    if (!gSelIsKindOfClass) gSelIsKindOfClass = r_sel("isKindOfClass:");
    if (!gSelSubviews)      gSelSubviews = r_sel("subviews");
    if (!gSelCount)         gSelCount = r_sel("count");
    if (!gSelObjectAtIndex) gSelObjectAtIndex = r_sel("objectAtIndex:");
    if (!gSelSuperview)     gSelSuperview = r_sel("superview");
}

static bool bc_is_kind(uint64_t view, uint64_t cls)
{
    if (!r_is_objc_ptr(view) || !r_is_objc_ptr(cls)) return false;
    return (r_msg(view, gSelIsKindOfClass, cls, 0, 0, 0) & 0xff) != 0;
}

static void bc_record(uint64_t view)
{
    if (!r_is_objc_ptr(view)) return;
    for (int i = 0; i < gBCFoundCount; i++) {
        if (gBCFound[i] == view) return;
    }
    if (gBCFoundCount >= kBCMaxFound) return;
    gBCFound[gBCFoundCount++] = view;
}

// [[view class] description] -> UTF-8 into buf. buf[0] = 0 on failure.
static void bc_class_name(uint64_t view, char *buf, size_t len)
{
    if (len) buf[0] = 0;
    if (!r_is_objc_ptr(view)) return;
    uint64_t cls = r_msg2(view, "class", 0, 0, 0, 0);
    if (!r_is_objc_ptr(cls)) return;
    uint64_t desc = r_msg2(cls, "description", 0, 0, 0, 0);
    if (r_is_objc_ptr(desc)) r_read_nsstring(desc, buf, len);
}

static bool bc_name_has_battery(const char *name)
{
    if (!name || !name[0]) return false;
    for (const char *p = name; *p; p++) {
        if ((*p == 'B' || *p == 'b') && strncasecmp(p, "battery", 7) == 0) return true;
    }
    return false;
}

// Cheap per-node walk: isKindOfClass against candidate battery classes and the
// signal-view anchor classes only (no class-name reads here).
static void bc_walk(uint64_t view, int depth)
{
    if (!r_is_objc_ptr(view) || depth > 14) return;

    for (int i = 0; i < kBatteryClassCandidateCount; i++) {
        if (bc_is_kind(view, gClsCandidate[i])) { bc_record(view); break; }
    }
    if (!gBCAnchorSignal) {
        if (bc_is_kind(view, gClsWifi) || bc_is_kind(view, gClsCell)) {
            gBCAnchorSignal = view;
        }
    }

    uint64_t subs = r_msg(view, gSelSubviews, 0, 0, 0, 0);
    if (!r_is_objc_ptr(subs)) return;
    uint64_t cnt = r_msg(subs, gSelCount, 0, 0, 0, 0);
    if (cnt == 0 || cnt > 128) return;
    for (uint64_t i = 0; i < cnt; i++) {
        uint64_t sub = r_msg(subs, gSelObjectAtIndex, i, 0, 0, 0);
        bc_walk(sub, depth + 1);
    }
}

// Scan one container's direct children by class name, recording "*Battery*".
static void bc_scan_children_by_name(uint64_t container)
{
    if (!r_is_objc_ptr(container)) return;
    uint64_t subs = r_msg(container, gSelSubviews, 0, 0, 0, 0);
    if (!r_is_objc_ptr(subs)) return;
    uint64_t cnt = r_msg(subs, gSelCount, 0, 0, 0, 0);
    if (cnt == 0 || cnt > 128) return;
    for (uint64_t i = 0; i < cnt; i++) {
        uint64_t sub = r_msg(subs, gSelObjectAtIndex, i, 0, 0, 0);
        char name[128];
        bc_class_name(sub, name, sizeof(name));
        if (bc_name_has_battery(name)) {
            log_user("[BATT] Found by name under container: %s\n", name);
            bc_record(sub);
        }
    }
}

static void bc_discover(void)
{
    gBCFoundCount = 0;
    gBCAnchorSignal = 0;
    gBCLayerCount = 0;
    bc_ensure_classes();

    uint64_t app = r_msg2_main(gClsUIApplication, "sharedApplication", 0, 0, 0, 0);
    if (!r_is_objc_ptr(app)) { log_user("[BATT] No sharedApplication.\n"); return; }

    // Path A: every window of every connected UIWindowScene.
    uint64_t scenes = r_msg2_main(app, "connectedScenes", 0, 0, 0, 0);
    if (r_is_objc_ptr(scenes)) {
        uint64_t allScenes = r_msg2_main(scenes, "allObjects", 0, 0, 0, 0);
        if (r_is_objc_ptr(allScenes)) {
            uint64_t scnt = r_msg(allScenes, gSelCount, 0, 0, 0, 0);
            if (scnt > 0 && scnt < 64) {
                for (uint64_t i = 0; i < scnt; i++) {
                    uint64_t scene = r_msg(allScenes, gSelObjectAtIndex, i, 0, 0, 0);
                    if (!r_is_objc_ptr(scene)) continue;
                    if (r_is_objc_ptr(gClsUIWindowScene) &&
                        !bc_is_kind(scene, gClsUIWindowScene)) continue;
                    uint64_t wins = r_msg2_main(scene, "windows", 0, 0, 0, 0);
                    if (!r_is_objc_ptr(wins)) continue;
                    uint64_t wcnt = r_msg(wins, gSelCount, 0, 0, 0, 0);
                    if (wcnt == 0 || wcnt > 64) continue;
                    for (uint64_t j = 0; j < wcnt; j++) {
                        uint64_t win = r_msg(wins, gSelObjectAtIndex, j, 0, 0, 0);
                        bc_walk(win, 0);
                    }
                }
            }
        }
    }

    // Path B: legacy [app windows], belt + braces.
    uint64_t windows = r_msg2_main(app, "windows", 0, 0, 0, 0);
    if (r_is_objc_ptr(windows)) {
        uint64_t cnt = r_msg(windows, gSelCount, 0, 0, 0, 0);
        if (cnt > 0 && cnt < 64) {
            for (uint64_t i = 0; i < cnt; i++) {
                uint64_t win = r_msg(windows, gSelObjectAtIndex, i, 0, 0, 0);
                bc_walk(win, 0);
            }
        }
    }

    // Fallback: no candidate class matched. Climb from the signal-view anchor
    // to its container(s) and class-name their children to find the battery.
    if (gBCFoundCount == 0 && r_is_objc_ptr(gBCAnchorSignal)) {
        log_user("[BATT] No candidate class matched; searching siblings of the signal view.\n");
        uint64_t container = r_msg(gBCAnchorSignal, gSelSuperview, 0, 0, 0, 0);
        bc_scan_children_by_name(container);
        if (r_is_objc_ptr(container)) {
            uint64_t grand = r_msg(container, gSelSuperview, 0, 0, 0, 0);
            bc_scan_children_by_name(grand);
        }
    }
}

// Probe one battery view: log class, responding getters (with current value
// pointer) and setters, then apply systemRedColor to every setter present.
// Walk the view's CALayer tree. CAShapeLayers (the battery body/fill/pin/bolt)
// carry their color in fillColor/strokeColor (CGColorRef), not in the view's
// UIColor properties; plain CALayers may tint via backgroundColor. Set those
// directly to the red CGColor and log the structure.
static void bc_color_layer_tree(uint64_t layer, int depth, uint64_t redCG, int *affected)
{
    if (!r_is_objc_ptr(layer) || depth > 6) return;
    char name[128];
    bc_class_name(layer, name, sizeof(name));
    bool isShape = r_responds(layer, "setFillColor:");
    log_user("        layer d%d %s%s\n", depth, name[0] ? name : "?", isShape ? " [shape]" : "");

    if (isShape) {
        r_msg2_main(layer, "setFillColor:", redCG, 0, 0, 0);
        if (r_responds(layer, "setStrokeColor:")) r_msg2_main(layer, "setStrokeColor:", redCG, 0, 0, 0);
        if (gBCLayerCount < kBCMaxLayers) gBCLayers[gBCLayerCount++] = layer;
        (*affected)++;
    } else if (depth >= 1 && r_responds(layer, "setBackgroundColor:")) {
        // A plain CALayer used as a fill tints via backgroundColor (CGColorRef).
        r_msg2_main(layer, "setBackgroundColor:", redCG, 0, 0, 0);
        if (gBCLayerCount < kBCMaxLayers) gBCLayers[gBCLayerCount++] = layer;
        (*affected)++;
    }
    if (r_responds(layer, "setNeedsDisplay")) r_msg2_main(layer, "setNeedsDisplay", 0, 0, 0, 0);

    uint64_t subs = r_msg2(layer, "sublayers", 0, 0, 0, 0);
    if (!r_is_objc_ptr(subs)) return;
    uint64_t cnt = r_msg(subs, gSelCount, 0, 0, 0, 0);
    if (cnt == 0 || cnt > 64) return;
    for (uint64_t i = 0; i < cnt; i++) {
        uint64_t sl = r_msg(subs, gSelObjectAtIndex, i, 0, 0, 0);
        bc_color_layer_tree(sl, depth + 1, redCG, affected);
    }
}

static int bc_probe_and_apply(uint64_t view, uint64_t redColor, uint64_t redCG)
{
    char name[128];
    bc_class_name(view, name, sizeof(name));
    log_user("[BATT] Battery view %s\n", name[0] ? name : "(class unknown)");

    for (int i = 0; i < kColorGetterCount; i++) {
        if (r_responds(view, kColorGetters[i])) {
            uint64_t cur = r_msg2(view, kColorGetters[i], 0, 0, 0, 0);
            log_user("      getter %-16s -> color=%s\n",
                     kColorGetters[i], cur ? "yes" : "nil");
        }
    }

    int applied = 0;
    for (int i = 0; i < kColorSetterCount; i++) {
        if (r_responds(view, kColorSetters[i])) {
            log_user("      setter %-18s responds -> applying systemRed\n",
                     kColorSetters[i]);
            r_msg2_main(view, kColorSetters[i], redColor, 0, 0, 0);
            applied++;
        }
    }
    if (applied == 0) {
        log_user("      (no UIColor setter responds)\n");
    }

    // The UIColor properties did not recolor the real glyph on iOS 27, so go to
    // the layer tree where StatusKitUI actually paints the battery.
    int layerAffected = 0;
    if (redCG) {
        uint64_t vlayer = r_msg2(view, "layer", 0, 0, 0, 0);
        if (r_is_objc_ptr(vlayer)) {
            log_user("      --- layer tree (CGColor set) ---\n");
            bc_color_layer_tree(vlayer, 0, redCG, &layerAffected);
            log_user("      layer color targets set: %d\n", layerAffected);
        }
    }

    // Nudge a re-render.
    if (r_responds(view, "setNeedsLayout"))  r_msg2_main(view, "setNeedsLayout", 0, 0, 0, 0);
    if (r_responds(view, "setNeedsDisplay")) r_msg2_main(view, "setNeedsDisplay", 0, 0, 0, 0);
    return applied + layerAffected;
}

bool battery_color_probe_and_redden(void)
{
    log_user("[BATT] Probing status-bar battery view (iOS 27 recolor attempt)...\n");
    bc_discover();

    if (gBCFoundCount == 0) {
        log_user("[FAIL] No battery view found. Open an app or the home screen so the status bar is on screen, then retry. If it keeps failing, the overlay approach is the way.\n");
        return false;
    }

    uint64_t red = r_msg2_main(gClsUIColor, "systemRedColor", 0, 0, 0, 0);
    if (!r_is_objc_ptr(red)) {
        red = r_msg2_main(gClsUIColor, "redColor", 0, 0, 0, 0);
    }
    if (!r_is_objc_ptr(red)) {
        log_user("[FAIL] Could not create a red UIColor.\n");
        return false;
    }
    uint64_t redCG = r_msg2_main(red, "CGColor", 0, 0, 0, 0);  // CGColorRef for CALayer

    log_user("[BATT] Found %d battery view(s). Applying red (UIColor + layer CGColor)...\n", gBCFoundCount);
    int totalApplied = 0;
    for (int i = 0; i < gBCFoundCount; i++) {
        totalApplied += bc_probe_and_apply(gBCFound[i], red, redCG);
    }

    // Hold red: iOS repaints the glyph right after a single set, so re-assert
    // the CGColor on the cached shape/fill layers for a few seconds. WATCH the
    // battery during this window — if it is reachable at all, it goes red here.
    if (redCG && gBCLayerCount > 0) {
        log_user("[BATT] Holding red on %d layer(s) for ~8s — WATCH THE BATTERY NOW.\n", gBCLayerCount);
        for (int iter = 0; iter < 40; iter++) {
            for (int i = 0; i < gBCLayerCount; i++) {
                r_msg2_main(gBCLayers[i], "setFillColor:", redCG, 0, 0, 0);
            }
            usleep(120000);  // ~120 ms between passes → ~8 s total
        }
        log_user("[BATT] Hold window ended.\n");
    }

    if (totalApplied > 0) {
        log_user("[OK] Red applied via %d target(s) (setters + layers), held ~8s. If you saw red, the real glyph IS reachable and we add persistence next (a respring restores stock). If you saw NO red at all, the layer tree is not the visible paint — overlay is the way.\n", totalApplied);
        return true;
    }
    log_user("[INFO] Battery view(s) found but nothing took color. The layer tree above shows the structure — next step is the overlay battery (any color).\n");
    return false;
}
