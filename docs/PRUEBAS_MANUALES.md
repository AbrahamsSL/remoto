# Guía de pruebas manuales — Remoto

Lista de verificación para validar los escenarios pendientes que requieren
equipos reales (Windows, dos redes distintas, sesión en reposo/corte con clave,
reinicio del PC con NVIDIA y medición del modo ahorro).

> **Antes de empezar:** asegúrate de no tener entrenamientos locales usando la
> GPU al mismo tiempo, para evitar caídas por falta de memoria de video.

---

## 1. Reposo vs. Cortar la sesión desde el celular (`sesion-reposo` / `pulido-2`)

**Objetivo:** comprobar que el usuario decide al salir si deja el computador
listo para volver rápido o bloqueado con usuario y contraseña.

**Condiciones previas:**
- El celular está **emparejado por QR** con el computador.
- En el computador están **creados el usuario y contraseña** de bloqueo de sesión.
- La opción **"Entrar sin aceptar aquí"** está **desactivada** (con ese acceso
  activo, el celular entraría directo aunque el reposo fallara).

**Pasos:**
1. Instala el APK más reciente en el celular Android y abre la versión
   correspondiente en el computador con **"Permitir que lo controlen"** activo.
2. Conéctate desde el celular, acepta en el computador y verifica que ves y
   controlas la pantalla.
3. Pulsa **Desconectar (X)** en la barra del visor y elige **Dejar en reposo**.
   - **Resultado esperado:** se cierra el visor en el celular; al volver a
     conectarte, entra sin pedir aceptación ni usuario y contraseña.
4. Vuelve a pulsar **Desconectar (X)** y elige **Cortar la sesión**.
   - **Resultado esperado:** al intentar reconectar, el computador exige
     **usuario y contraseña**.
5. Ingresa una contraseña incorrecta.
   - **Resultado esperado:** la conexión se rechaza con aviso claro y no se
     muestra la pantalla remota.
6. Ingresa las credenciales correctas.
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
5. **Prueba de ping tras suspensión / pérdida silenciosa:** ejecuta
   `remoto-server` en **otro equipo** distinto al PC controlado (si ambos corren
   en el mismo PC, suspenderlo puede no cortar el socket local), suspende el PC
   controlado 30 segundos y despiértalo, esperando cerca de **1 minuto** (el
   ping WebSocket corre cada 20 s).
   - **Resultado esperado:** la app detecta la pérdida silenciosa del servidor
     (`pulido-2`) y vuelve automáticamente a estado **Listo**.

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
4. **Cambio de carpeta:** pulsa primero **Salir** en la instancia activa (si no,
   la instancia única solo traerá al frente la ventana existente). Copia la
   carpeta de Remoto a otra ruta temporal y ábrela desde ahí.
   - **Resultado esperado:** `Exec=` en `cl.remoto.remoto.desktop` se actualiza
     automáticamente a la nueva ruta.
   - **Importante al terminar este paso:** pulsa **Salir** en la copia temporal
     y vuelve a abrir la versión instalada definitiva para que el arranque no
     quede apuntando a la carpeta temporal (o desactiva el arranque).
5. Desactiva **"Abrir al iniciar sesión"** en Ajustes.
   - **Resultado esperado:** el archivo `.desktop` se elimina por completo.

---

## 5. Medición real del modo ahorro (`tools/medir_calidad.py`)

**Objetivo:** comprobar con cifras que **Ahorro de datos** reduce de forma
medible el consumo de red frente a **Alta** o **Automática**.

> **Nota sobre la interfaz de red:** por defecto el script mide `tailscale0` si
> existe. Sin embargo, si el celular y el computador están en la **misma red
> local**, WebRTC puede enviar el video directo por Wi-Fi o Ethernet y
> `tailscale0` marcaría casi cero. En ese caso indica la interfaz real con
> `--interfaz <nombre>` (por ejemplo `wlp0s20f3` o `enp3s0`, visibles con
> `ip -br link`). Además, `/proc/net/dev` contabiliza todo el tráfico de esa
> interfaz, por lo que conviene cerrar descargas o streaming de otros programas
> durante los 60 segundos de prueba.

1. Conecta el celular al computador y reproduce actividad visual comparable
   (por ejemplo, desplazamiento continuo en un navegador o video en pantalla).
2. En el celular, selecciona calidad **Alta** y ejecuta en el computador Linux:
   ```sh
   python3 tools/medir_calidad.py medir --etiqueta alta --duracion 60
   ```
   *(Agrega `--interfaz <nombre>` si el tráfico no sale por `tailscale0`.)*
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
     en `alta` (20 Mbps / 30 fps) o `automatica` (10 Mbps / 30 fps), y el
     indicador en el visor muestra retraso (`ms`), cuadros por segundo (`fps`) y
     datos acumulados.
