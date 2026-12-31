#ifndef FLUTTER_MY_APPLICATION_H_
#define FLUTTER_MY_APPLICATION_H_

#include <gtk/gtk.h>

G_DECLARE_FINAL_TYPE(MyApplication,
                     my_application,
                     MY,
                     APPLICATION,
                     GtkApplication)

/**
 * my_application_new:
 *
 * Creates a new Flutter-based application.
 *
 * Returns: a new #MyApplication.
 */
MyApplication* my_application_new();

/**
 * my_application_created_window:
 *
 * Indica si esta instancia creó la ventana principal (GTK/EGL), a diferencia de
 * una invocación secundaria de instancia única.
 */
gboolean my_application_created_window(MyApplication* self);

#endif  // FLUTTER_MY_APPLICATION_H_
