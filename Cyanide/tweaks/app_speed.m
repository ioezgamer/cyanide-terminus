//
//  app_speed.m
//  Cyanide
//
//  Our own first custom tweak. It reuses Cyanide's existing, verified drag
//  coefficient primitive (darksword_drag_coefficient_apply) and exposes it as a
//  simple "App Speed" control. Pure RemoteCall/KRW: no re-signing, no file
//  access. The change is a live SpringBoard memory patch, so a respring reverts
//  it to stock.
//

#include "app_speed.h"
#import "darksword_drag.h"
#import "../LogTextView.h"

bool app_speed_apply(double coefficient)
{
    if (coefficient < 0.05) coefficient = 0.05;   // guard against unusably fast
    if (coefficient > 5.0)  coefficient = 5.0;    // or unusably slow values

    log_user("[APP SPEED] Setting SpringBoard animation drag coefficient to %.2f "
             "(1.00 = stock, lower = faster).\n", coefficient);

    bool ok = darksword_drag_coefficient_apply(coefficient);
    if (ok) {
        log_user("[OK] App animation speed updated. It applies to the next "
                 "animations; a respring restores stock.\n");
    } else {
        log_user("[FAIL] Could not set app animation speed. Run the chain again and retry.\n");
    }
    return ok;
}
