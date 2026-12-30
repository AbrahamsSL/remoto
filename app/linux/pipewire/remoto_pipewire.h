#ifndef REMOTO_PIPEWIRE_H_
#define REMOTO_PIPEWIRE_H_

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Va en una biblioteca aparte, que se abre solo en Wayland, para que la app
// siga funcionando en equipos con X11 y sin PipeWire.

typedef struct RemotoCapture RemotoCapture;

// Cuadro I420. Se llama desde el hilo de captura.
typedef void (*RemotoFrameCallback)(void* user, int width, int height,
                                    const uint8_t* y, int stride_y,
                                    const uint8_t* u, const uint8_t* v,
                                    int stride_uv);
// El video terminó sin que se pidiera. Se llama una vez, desde el mismo hilo;
// no se puede llamar a remoto_capture_stop desde aquí.
typedef void (*RemotoLostCallback)(void* user);

// Siempre se queda con `fd`. Devuelve NULL si no se pudo conectar.
__attribute__((visibility("default"))) RemotoCapture* remoto_capture_start(
    int fd, uint32_t node, RemotoFrameCallback on_frame,
    RemotoLostCallback on_lost, void* user);

// Al volver, ya no habrá más llamadas.
__attribute__((visibility("default"))) void remoto_capture_stop(
    RemotoCapture* capture);

#ifdef __cplusplus
}
#endif

#endif  // REMOTO_PIPEWIRE_H_
