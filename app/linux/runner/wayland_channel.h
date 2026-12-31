#ifndef RUNNER_WAYLAND_CHANNEL_H_
#define RUNNER_WAYLAND_CHANNEL_H_

#include <flutter_linux/flutter_linux.h>

// Canal con la app para lo que en Wayland hay que hacer en código nativo:
// llevar el video de PipeWire a WebRTC y leer la distribución del teclado.
//
// flutter_webrtc también captura por el portal, pero abre su propia sesión.
// Habría que dar permiso dos veces, una para ver y otra para controlar.
void wayland_channel_register(FlBinaryMessenger* messenger);

// Detiene capturas pendientes, cierra el socket temporal y libera el canal.
void wayland_channel_unregister();

#endif  // RUNNER_WAYLAND_CHANNEL_H_
