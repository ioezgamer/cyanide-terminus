//
//  app_speed.h
//  Cyanide
//
//  "App Speed" tweak: scales the speed of every SpringBoard UI animation
//  (opening/closing apps, multitasking, folders) by overriding the UIKit
//  animation drag coefficient live in SpringBoard memory. A value below 1.0
//  makes animations faster; above 1.0 slower; 1.0 is stock. The SpringBoard
//  RemoteCall session must be open before calling (the caller handles that).
//

#ifndef app_speed_h
#define app_speed_h

#include <stdbool.h>

// coefficient: 1.0 = stock, <1.0 faster, >1.0 slower. Clamped to [0.05, 5.0].
bool app_speed_apply(double coefficient);

#endif /* app_speed_h */
