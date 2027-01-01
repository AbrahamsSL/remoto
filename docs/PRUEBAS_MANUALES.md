# Guía de pruebas manuales — Remoto

Lista de verificación para validar los escenarios pendientes que requieren
equipos reales (Windows, dos redes distintas, sesión en reposo/corte con clave,
reinicio del PC con NVIDIA y medición del modo ahorro).

> **Antes de empezar:** asegúrate de no tener entrenamientos locales usando la
> GPU al mismo tiempo, para evitar caídas por falta de memoria de video.

---

## 1. Reposo vs. Cortar sesión desde el celular (`sesion-reposo` / `pulido-2`)

**Objetivo:** comprobar que el usuario decide al salir si deja el computador
listo para volver rápido o bloqueado con usuario y contraseña.

1. Instala el APK más reciente en el celular Android y abre la versión
   correspondiente en el computador.
2. En el computador, configura usuario/contraseña de bloqueo de sesión si está
   disponible y activa **"Permitir que lo controlen"**.
3. Conéctate desde el celular y verifica que ves y controlas la pantalla.
4. Pulsa **Desconectar (X)** en la barra del visor y elige **Dejar en reposo**.
   - **Resultado esperado:** se cierra el visor en el celular; al volver a
     conectarte, entra sin pedir usuario ni contraseña nuevamente.
5. Vuelve a pulsar **Desconectar (X)** y elige **Cortar sesión**.
   - **Resultado esperado:** el computador exige **usuario y contraseña** al
     intentar reconectar.
6. Ingresa una contraseña incorrecta.
   - **Resultado esperado:** la conexión se rechaza con aviso claro y no se
     muestra la pantalla remota.
7. Ingresa las credenciales correctas.
   - **Resultado esperado:** recupera el control normalmente.

---

## 2. Dos redes distintas (Tailscale real)

**Objetivo:** confirmar que la conexión WebRTC funciona cuando celular y
computador no comparten el mismo acceso a internet.

1. Deja el computador conectado a Wi-Fi o Ethernet de casa/oficina (con
   Tailscale activo y `remoto-server` escuchando en la IP `100.x.y.z`).
2. Desactiva Wi-Fi en el celular Android y usa **datos móviles (4G/5G)** con
   Tailscale activo.
3. Conéctate desde el celular al computador guardado.
   - **Resultado esperado:** conecta y muestra imagen fluida sin errores de ICE.
4. En el celular, activa Modo Avión por 10 segundos y vuelve a desactivarlo.
   - **Resultado esperado:** el visor detecta el corte y reconecta solo; el
     computador no queda colgado en "Listo" falso.
5. En el computador, suspende el equipo 30 segundos y despiértalo.
   - **Resultado esperado:** el ping WebSocket detecta la pérdida silenciosa del
     servidor (`pulido-2`) y vuelve automáticamente a estado **Listo**.

---

## 3. Windows en uso real

**Objetivo:** validar el binario nativo de Windows (`remoto-windows`) que hasta
ahora solo se ha compilado en CI.

1. Descomprime el artefacto `remoto-windows` y abre `remoto.exe`.
   - **Resultado esperado:** la ventana abre con el ícono propio (`#0B6E6E`) y
     en **Ajustes** se ve la versión real de compilación (`1.0.0 (<run>)`).
2. Con **"Permitir que lo controlen"** activo, cierra la ventana con la `X`.
   - **Resultado esperado:** la ventana se oculta y aparece el ícono junto al
     reloj; el equipo sigue accesible desde el celular.
3. Abre `remoto.exe` una segunda vez.
   - **Resultado esperado:** no abre una segunda ventana ni muestra error
     `4001`; trae al frente la ventana ya existente.
4. Desde el Administrador de Tareas, reinicia **`explorer.exe`**.
   - **Resultado esperado:** el ícono de Remoto reaparece solo junto al reloj.
5. Haz clic derecho sobre el ícono de bandeja:
   - Sin nadie conectado: debe mostrar **Abrir Remoto** y **Salir** (sin
     *Desconectar*).
   - Con el celular conectado: debe mostrar **Abrir Remoto**, **Desconectar** y
     **Salir**, y el tooltip debe indicar quién controla el equipo.
6. Prueba **Desconectar** y luego **Salir**.
   - **Resultado esperado:** *Desconectar* corta al visor; *Salir* cierra
     `remoto.exe` por completo (verificado en Administrador de Tareas).
7. Prueba **Olvidar** un equipo guardado:
   - **Resultado esperado:** aparece el diálogo de confirmación; **Cancelar** lo
     conserva y **Olvidar** lo elimina.

---

## 4. Reinicio del PC, arranque automático y cierre con NVIDIA (Linux KDE Wayland)

**Objetivo:** validar el arranque automático tras reiniciar, el seguimiento de
carpeta (`pulido-2`) y el cierre limpio en equipo con driver NVIDIA.

1. En **Ajustes**, activa **"Abrir al iniciar sesión"**.
   - **Resultado esperado:** se crea `~/.config/autostart/cl.remoto.remoto.desktop`
     apuntando al ejecutable actual.
2. Reinicia el computador e inicia sesión en KDE Wayland.
   - **Resultado esperado:** Remoto abre solo y el ícono aparece en la bandeja
     (aunque Plasma tarde unos segundos en levantar `StatusNotifierWatcher`).
3. Oculta la ventana cerrando con `X`, vuélvela a abrir desde el ícono de
   bandeja y luego pulsa **Salir** en el menú del ícono.
   - **Resultado esperado:** cierra limpio sin crash de `libEGL_nvidia` ni aviso
     de DrKonqi (`coredumpctl list` sin nuevos volcados de `remoto`).
4. Copia la carpeta de Remoto a otra ruta temporal y ábrela desde ahí.
   - **Resultado esperado:** `Exec=` en `cl.remoto.remoto.desktop` se actualiza
     automáticamente a la nueva ruta.
5. Desactiva **"Abrir al iniciar sesión"** en Ajustes.
   - **Resultado esperado:** el archivo `.desktop` se elimina por completo.

---

## 5. Medición real del modo ahorro (`tools/medir_calidad.py`)

**Objetivo:** comprobar con cifras que **Ahorro de datos** reduce de forma
medible el consumo de red frente a **Alta** o **Automática**.

1. Conecta el celular al computador y reproduce actividad visual comparable
   (por ejemplo, desplazamiento continuo en un navegador o video en pantalla).
2. En el celular, selecciona calidad **Alta** y ejecuta en el computador Linux:
   ```sh
   python3 tools/medir_calidad.py medir --etiqueta alta --duracion 60
   ```
3. Cambia en el celular a **Ahorro de datos** (repite el mismo movimiento en
   pantalla) y ejecuta:
   ```sh
   python3 tools/medir_calidad.py medir --etiqueta ahorro --duracion 60
   ```
4. Compara ambos resultados:
   ```sh
   python3 tools/medir_calidad.py comparar mediciones_calidad.csv
   ```
   - **Resultado esperado:** la tasa en `kbps` y los `MB` totales en modo
     `ahorro` (tope 1.5 Mbps / 15 fps / escala 1.5×) son claramente menores que
     en `alta` (10–20 Mbps / 30 fps), y el indicador en el visor muestra retraso
     (`ms`), cuadros por segundo (`fps`) y datos acumulados.
