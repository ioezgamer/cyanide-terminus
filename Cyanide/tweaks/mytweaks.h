//
//  mytweaks.h
//  "Mis Tweaks": cinco cambios one-shot en vivo sobre SpringBoard via RemoteCall.
//  Todas corren DENTRO de @synchronized(settings_rc_lock()) con una sesion de
//  SpringBoard ya abierta (settings_ensure_springboard_remote_call_locked()).
//
#ifndef mytweaks_h
#define mytweaks_h

#import <stdbool.h>
#import <stdint.h>

// 1. Gira cada SBIconListView del Home 180 grados (setTransform {-1,0,0,-1,0,0}).
bool mytweaks_flip_home_in_session(void);

// 2. Redondea la layer del _iconImageView de cada SBIconView.
//    radius<=0 => automatico (~22.5% del ancho), como el themer.
bool mytweaks_round_icons_in_session(double radius);

// 3. Reemplaza el glass del dock por una UIView plana con color solido (RGBA 0..1).
bool mytweaks_solid_dock_in_session(double r, double g, double b, double a);

// 4. Oculta la vista de la lista de notificaciones del Lock Screen (setHidden:YES).
bool mytweaks_hide_lock_notifications_in_session(void);

// 5. Pone la grilla de las carpetas en cols x rows (layoutConfiguration de
//    SBIconLocationFolder) y escribe el ivar listGridSize del folder.
bool mytweaks_folder_grid_in_session(int cols, int rows);

// 6. "Casa Viva": los iconos del Home respiran en bucle (CABasicAnimation
//    aditiva autoreverse infinita sobre transform.scale + opacity).
bool mytweaks_living_home_in_session(void);

// 7. "Signos Vitales": muestrea CPU/RAM del sistema (sampler seguro) y aplica
//    el mismo latido con intensidad/velocidad derivadas de la carga actual.
bool mytweaks_vital_signs_in_session(void);

#endif /* mytweaks_h */
