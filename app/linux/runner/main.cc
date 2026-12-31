#include <unistd.h>

#include <cstdio>

#include "my_application.h"

int main(int argc, char** argv) {
  MyApplication* app = my_application_new();
  int status = g_application_run(G_APPLICATION(app), argc, argv);
  gboolean created_window = my_application_created_window(app);
  g_clear_object(&app);
  if (created_window) {
    // Evita el SIGSEGV en el manejador atexit de libEGL_nvidia tras destruir la
    // ventana GTK/Flutter: aquí el motor, los canales y GApplication ya se
    // liberaron y Dart guardó ajustes, restore_token y bandeja antes de salir.
    std::fflush(nullptr);
    _exit(status);
  }
  return status;
}
