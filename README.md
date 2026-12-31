# Remoto

Control remoto de computadores y teléfonos, con un solo código fuente en Flutter
para Windows, macOS, Linux, Android, iOS y web.

El video y el control viajan directo entre los equipos, cifrados (WebRTC). Un
servidor propio, muy liviano, solo los presenta entre sí.

## Qué puede hacer cada plataforma

| Plataforma  | Controlar otros | Ser controlada |
|-------------|:---:|---|
| Windows     | Sí | Sí. No alcanza ventanas de administrador, avisos de UAC ni la pantalla de bloqueo |
| macOS       | Sí | Sí, tras autorizar Grabación de pantalla y Accesibilidad |
| Linux       | Sí | Sí, con X11 o Wayland. En Wayland el escritorio pide permiso una vez |
| Android     | Sí | Sí, activando su servicio de Accesibilidad. Android pide aceptar la captura en cada conexión |
| iPhone/iPad | Sí | No: iOS no lo permite a ninguna app |
| Navegador   | Sí | No |

## Probar en tu red local

Con [Flutter](https://docs.flutter.dev/get-started/install) 3.50 instalado:

```sh
# 1. En un computador: compilar la web y levantar el servidor
cd app && flutter build web --release --no-web-resources-cdn
cd ../server && dart pub get
WEB_ROOT=../app/build/web dart run bin/server.dart
# PowerShell: $env:WEB_ROOT="../app/build/web"; dart run bin/server.dart

# 2. En el computador que quieres controlar
cd app && flutter run --release -d windows   # o macos, linux
```

3. En la app, abre **Ajustes** y escribe `IP-DEL-SERVIDOR:8080`. Activa
   **Permitir que lo controlen** y pulsa **Emparejar un dispositivo**.
4. En el teléfono instala la app, pulsa **Emparejar con un computador** y escanea
   el QR. Comprueba que ambas pantallas muestren el mismo número y acepta en el
   computador. Desde el navegador (`http://IP-DEL-SERVIDOR:8080`) se pega el
   código en vez de escanearlo.

El QR dura 2 minutos y sirve una sola vez. Los equipos emparejados quedan en
**Dispositivos autorizados**; **Revocar** les quita el acceso y corta su sesión
si están conectados.

Para que entren sin que nadie acepte en el computador, activa **Entrar sin
aceptar aquí**. Remoto debe estar abierto y la sesión iniciada en ese equipo.

**Aceptar también ID y clave** permite entrar sin emparejar. Viene desactivado.

En Linux se necesita PipeWire o PulseAudio. Para compilar:
`ninja-build libgtk-3-dev libsecret-1-dev libpulse-dev libpipewire-0.3-dev liblzma-dev`.

### Salir desde el celular

Al salir de una sesión, el celular pregunta cómo dejarla:

- **Dejar en reposo:** se detiene el video. Durante 8 horas se vuelve sin
  contraseña y sin que nadie acepte en el computador. El reposo termina al salir
  de Remoto allá, o antes con **Terminar reposo** o **Desconectar**.
- **Cortar la sesión:** para volver hay que escribir usuario y contraseña. El
  computador lo exige aunque se reinstale o modifique la app del celular.

El usuario y la contraseña se crean en el computador, en **Este equipo**. Son
solo de Remoto. Si se olvidan, se cambian ahí mismo o se vuelve a emparejar con
el QR. Tras cinco errores seguidos hay que esperar, cada vez más.

La pregunta no aparece si se pulsa Inicio o se cierra la app desde Recientes: en
ese caso el celular sigue autorizado como siempre. Con **Aceptar también ID y
clave** activo, quien los tenga entra sin esa contraseña.

### Linux con Wayland

Remoto usa el portal del escritorio (`xdg-desktop-portal`), que decide qué se
comparte. Con X11 funciona sin portal; la app elige según la sesión.

1. En KDE: `sudo apt install xdg-desktop-portal xdg-desktop-portal-kde pipewire`.
   Si faltaba algo, cierra la sesión y vuelve a entrar.
2. Al activar **Permitir que lo controlen** aparece un aviso con **Autorizar**.
   Púlsalo y acepta en la ventana de KDE, dejando que recuerde el permiso. Así
   podrás entrar cuando no estés frente al equipo.
3. Desactivar el control borra el permiso guardado. También puedes cortar una
   conexión desde el indicador del escritorio.

El permiso guardado se renueva en cada conexión. Si deja de valer, KDE vuelve a
preguntar en la pantalla del computador.

Límites conocidos:

- Hasta Plasma 6.7, KDE solo acepta caracteres que existan en la distribución de
  teclado activa. La ñ y los acentos funcionan con teclado español o
  latinoamericano; un emoji no se escribe.
- No alcanza la pantalla de bloqueo ni la de inicio de sesión.
- Si desconectas un monitor durante una conexión, su imagen puede quedar fija.

#### Comprobarlo en tu equipo

La integración se probó con un portal simulado, no con un escritorio KDE real.
Estos son los puntos por revisar:

1. `echo $XDG_SESSION_TYPE` responde `wayland`.
2. **Autorizar** muestra una sola ventana de KDE, y al aceptar desaparece el
   aviso de Remoto.
3. Al conectar desde el teléfono se ve la pantalla sin otra pregunta.
4. El cursor llega a las cuatro esquinas, también con la pantalla escalada
   (125 % o 150 %) y en cada monitor.
5. En un editor, escribir `ñÑ áéíóú ü ¿¡ @ # € { }` da exactamente eso.
6. La rueda avanza a una velocidad normal.
7. Activar el modo avión apenas se pulsa conectar, volver y conectar de nuevo no
   muestra otra pregunta en el computador.
8. Cerrar Remoto, reiniciar el computador y conectar no vuelve a preguntar.
9. Dejar de compartir desde el indicador de KDE corta la conexión en el teléfono.
10. Desactivar **Permitir que lo controlen** y activarlo vuelve a pedir permiso.

Si algo falla, ejecuta `./remoto` desde una terminal, repite el paso y guarda lo
que imprima, junto con `plasmashell --version` y
`journalctl --user -b -u xdg-desktop-portal -u plasma-xdg-desktop-portal-kde`.

## Usarlo con Tailscale

Permite conectarse desde cualquier red sin contratar un servidor: el de Remoto
corre en el mismo computador que quieres controlar, que debe estar encendido y
sin suspenderse. Instala [Tailscale](https://tailscale.com/download) en el
computador y en el teléfono, con la misma cuenta.

Compila el servidor una vez y anota la IP de Tailscale del computador (`100.x.y.z`):

```sh
cd server && dart pub get && dart compile exe bin/server.dart -o remoto-server
# en Windows: -o remoto-server.exe
tailscale ip -4
```

`LISTEN_ADDRESS` hace que el servidor escuche solo en esa IP, y no en el Wi-Fi.
Si Tailscale aún no está conectado, el servidor termina con un aviso; los
arranques automáticos de abajo lo reintentan. Su aviso «sin TURN» no importa aquí:
Tailscale ya resuelve esas redes.

**Linux.** Copia el servidor con `sudo install remoto-server /usr/local/bin/`,
crea `/etc/systemd/system/remoto.service` con tu IP y actívalo con
`sudo systemctl enable --now remoto`:

```ini
[Unit]
Description=Servidor de Remoto
After=tailscaled.service

[Service]
Environment=LISTEN_ADDRESS=100.x.y.z
ExecStart=/usr/local/bin/remoto-server
DynamicUser=yes
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
```

**Windows.** En PowerShell como administrador, con tu usuario de siempre. Cambia
la IP y las rutas. El servidor parte al iniciar sesión:

```powershell
$servidor = "C:\Remoto\remoto-server.exe"
$app = "C:\Remoto\remoto.exe"
$bucle = "`$env:LISTEN_ADDRESS='100.x.y.z'; while (1) { & '$servidor'; Start-Sleep 5 }"
Register-ScheduledTask "Servidor de Remoto" -Trigger (New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME") `
  -Action (New-ScheduledTaskAction powershell.exe "-WindowStyle Hidden -Command `"$bucle`"") `
  -Settings (New-ScheduledTaskSettingsSet -ExecutionTimeLimit 0 -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries)
Start-ScheduledTask "Servidor de Remoto"
foreach ($p in $servidor, $app) {
  New-NetFirewallRule -DisplayName "Remoto por Tailscale" -Program $p -Direction Inbound -Action Allow -RemoteAddress 100.64.0.0/10
}
```

**En la app del computador**, abre **Ajustes** y escribe `100.x.y.z:8080`, no
`localhost`: esa dirección es la que va en el QR. Después empareja como siempre.
Si ya habías emparejado con otra dirección, hazlo de nuevo.

**Android.** Activa la VPN de Tailscale antes de escanear el QR y cada vez que te
conectes. Si limitaste Tailscale a ciertas apps, incluye a Remoto.

Si usas el nombre del equipo en vez de la IP, escribe `ws://` delante:
`ws://mi-pc.mi-red.ts.net:8080`.

## Usarlo desde internet, con un servidor propio

Necesitas un servidor con IP pública y un dominio que apunte a él. Abre los
puertos 80 y 443 (TCP), 3478 (TCP y UDP) y 49160-49400 (UDP).

```sh
cd deploy && cp .env.example .env   # completar los tres valores
docker compose up -d --build
```

Esto instala el servidor con la versión web, HTTPS automático (Caddy) y un relé
TURN (coturn), necesario cuando las redes bloquean la conexión directa, algo
habitual en datos móviles y empresas.

## Instaladores

`.github/workflows/build.yml` compila las versiones de Windows, Linux,
Android y web en GitHub Actions cuando lo inicias a mano (**Actions → Compilar →
Run workflow**). La variable de repositorio `REMOTO_SERVER` deja configurado tu
servidor. Windows mostrará una advertencia, porque su versión no está firmada.

El APK se firma siempre con la misma llave, para poder actualizarlo sin
desinstalar. Está en los secretos `ANDROID_KEYSTORE` (el archivo PKCS#12, con
alias `remoto`, en base64) y `ANDROID_KEYSTORE_PASSWORD`. Si usas otra, cambia
también su huella, `ANDROID_CERT`, en el flujo. Guarda un respaldo: sin la llave
hay que desinstalar la app y emparejar de nuevo.

## Seguridad

- Cada equipo tiene su propio par de llaves Ed25519. La privada nunca sale de él.
- El QR lleva la llave pública del computador y un secreto temporal. El secreto
  no pasa por el servidor: el teléfono solo envía una prueba de que lo conoce.
- El número de ambas pantallas sale de un valor al azar de cada equipo, y cada
  uno fija el suyo antes de conocer el otro. Ni quien haya fotografiado el QR y
  controle el servidor puede elegir un número que coincida: por eso hay que
  compararlo antes de aceptar.
- En cada conexión, ambos lados firman un desafío nuevo junto con la descripción
  de la conexión, que incluye la huella del cifrado. Un servidor comprometido no
  puede ver la pantalla, suplantar a un equipo ni repetir una conexión anterior.
- La pantalla no se captura hasta comprobar la identidad y, por defecto, hasta
  que alguien acepte.
- Con **Aceptar también ID y clave** activado, quien tenga ambos controla el
  equipo. La clave tampoco pasa por el servidor.
- Las llaves se guardan en el almacén seguro del sistema: Keystore en Android,
  Credenciales en Windows, el llavero en Apple y Secret Service (GNOME Keyring o
  KWallet) en Linux. Si en Linux no hay ninguno activo, quedan sin cifrar en la
  carpeta del usuario y la app lo avisa.
- Un navegador que abre la página por `http://` no ofrece almacén seguro y las
  guarda sin cifrar. Usa HTTPS o la app instalada.

## Estructura

- `protocol/`: identidad, emparejamiento y firmas; lo comparten la app y el servidor.
- `server/`: servidor de encuentro.
- `app/lib/host/`: compartir este equipo. `input/` mueve el mouse y escribe en
  cada sistema operativo.
- `app/lib/viewer/`: controlar otro equipo, con mouse, teclado o pantalla táctil.
- `deploy/`: despliegue con Docker.

## Pendiente

Transferencia de archivos, sonido, inicio automático con el sistema y servicio de
Windows para la pantalla de bloqueo.
