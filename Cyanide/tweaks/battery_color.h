//
//  battery_color.h
//  Cyanide
//
//  Probe + recolor for the SpringBoard status-bar battery glyph.
//

#ifndef battery_color_h
#define battery_color_h

#include <stdbool.h>

// Discovers the status-bar battery view(s) on this device, logs the exact
// class name and which color selectors they respond to, then attempts to
// recolor them to a fixed system color (one-shot; a repaint may restore it).
// This first version is a probe: its on-screen log tells us the real iOS 27
// class/selectors so a persistent IMP-hook version can follow.
//
// Requires an already-open SpringBoard RemoteCall session.
// Returns true if at least one battery view was found and a color setter ran.
bool battery_color_probe_and_redden(void);

#endif /* battery_color_h */
