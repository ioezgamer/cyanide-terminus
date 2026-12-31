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

// ---- Tanda Beta 8 ----

// Vidrio liquido.
// 8. Cambia la receta del cristal del dock (true=dockLight, false=dockDark).
bool mytweaks_glass_recipe_swap_in_session(bool forceLight);
// 9. Tiñe el cristal vivo del dock sin aplanarlo (RGBA 0..1, alpha baja).
bool mytweaks_glass_dock_tint_in_session(double r, double g, double b, double a);
// 10. Tiñe el material de fondo de cada carpeta (RGBA 0..1).
bool mytweaks_glass_folders_tint_in_session(double r, double g, double b, double a);

// Temas de iconos (procedurales).
// 11/12. Overlay de color recortado sobre cada icono (Oscuro / Monocromo).
bool mytweaks_icons_tint_overlay_in_session(double r, double g, double b, double a);
// 13. Borde + radio uniforme en cada icono.
bool mytweaks_icons_frame_in_session(double width, double r, double g, double b, double a, double radius);
// 14. Opacidad fija de cada icono (0..1).
bool mytweaks_icons_ghost_in_session(double opacity);

// Barra.
// 15. Radio de las esquinas del fondo del dock.
bool mytweaks_dock_corner_radius_in_session(double radius);
// 16. Color de los puntos de pagina (experimental).
bool mytweaks_page_dots_color_in_session(double r, double g, double b, double a);

// Extras.
// 17. Modo Zen: oculta todas las etiquetas y atenua los iconos (dim 0..1).
bool mytweaks_zen_mode_in_session(double dim);
// 18. Dispersion aleatoria: rotacion+traslacion sutil por icono.
bool mytweaks_scatter_in_session(double angAmp, double transAmp);

// ---- Tanda Beta 8e (via rapida KVC: el loop corre dentro de SpringBoard) ----
// 19. Sombra suave bajo cada icono (opacidad 0..1, radio, color RGB 0..1).
bool mytweaks_icons_shadow_in_session(double opacity, double radius,
                                      double r, double g, double b);
// 20. Inclina todos los iconos un angulo uniforme (grados).
bool mytweaks_tilt_in_session(double degrees);
// 21. Escala uniforme de todos los iconos (factor 0.2..2.0).
bool mytweaks_scale_in_session(double factor);
// 22. Restaurar Todo: devuelve los iconos a su estado normal sin reiniciar.
bool mytweaks_reset_all_in_session(void);
// 23. Atenuar Todo: opacidad del icono completo (imagen + etiqueta), 0..1.
bool mytweaks_icons_dim_in_session(double alpha);

// ---- No-icono: dock y puntos de pagina ----
// 24. Opacidad del fondo del dock (0=flotante, 1=normal).
bool mytweaks_dock_opacity_in_session(double alpha);
// 25. Borde de color en el fondo del dock.
bool mytweaks_dock_border_in_session(double width, double r, double g, double b, double a);
// 26. Sombra bajo el fondo del dock.
bool mytweaks_dock_shadow_in_session(double opacity, double radius);
// 27. Ocultar los puntos de pagina.
bool mytweaks_page_dots_hide_in_session(void);
// 28. Escalar los puntos de pagina (factor 0.3..3.0).
bool mytweaks_page_dots_scale_in_session(double factor);

// ---- Efectos vivos (CABasicAnimation; se quitan con Restaurar Todo) ----
// 29. Girar: rotacion continua infinita (seg por vuelta).
bool mytweaks_spin_in_session(double seconds);
// 30. Flotar: sube/baja suave (amplitud px, medio periodo seg).
bool mytweaks_float_in_session(double amplitude, double seconds);
// 31. Bambolear: rotacion ida/vuelta (grados, seg).
bool mytweaks_wobble_in_session(double degrees, double seconds);
// 32. Pulso: escala ida/vuelta (delta, seg).
bool mytweaks_pulse_in_session(double scaleDelta, double seconds);
// 33. Ola: flotar en cascada por el Home (amplitud px, seg).
bool mytweaks_wave_in_session(double amplitude, double seconds);
// 34. Atenuar Etiquetas: opacidad de los nombres bajo los iconos (0..1).
bool mytweaks_labels_fade_in_session(double alpha);

#endif /* mytweaks_h */
