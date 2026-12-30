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
| Linux (X11) | Sí | Sí. Con Wayland no se puede controlar |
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
   **Permitir que lo controlen**; verás un ID y una clave.
4. En el teléfono abre `http://IP-DEL-SERVIDOR:8080`, o instala la app, e ingresa
   ese ID y esa clave.

Para entrar sin que nadie acepte en el otro lado, activa **Entrar solo con la
clave**. Remoto debe estar abierto y la sesión iniciada en ese equipo.

En Linux se necesita X11 y PipeWire o PulseAudio. Para compilar:
`ninja-build libgtk-3-dev libsecret-1-dev libpulse-dev liblzma-dev`.

## Usarlo desde internet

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

`.github/workflows/build.yml` compila las seis versiones en GitHub
Actions cuando lo inicias a mano (**Actions → Compilar → Run workflow**). La
variable de repositorio `REMOTO_SERVER` deja configurado tu servidor. Antes de
distribuirlos falta firmarlos: Android usa la llave de depuración, macOS y
Windows mostrarán advertencias, e iOS exige una cuenta de desarrollador de Apple.

## Seguridad

- La clave la genera la app (12 caracteres al azar) y nunca pasa por el servidor.
- Cada extremo firma su descripción de conexión, que incluye la huella del
  cifrado, con una llave derivada de la clave. Un servidor comprometido no puede
  ver la pantalla ni suplantar a un equipo.
- La pantalla no se captura hasta comprobar la clave y, por defecto, hasta que
  alguien acepte.
- Quien tenga el ID y la clave controla el equipo. Si se filtra, usa **Cambiar la
  clave**.
- Las claves se guardan en el llavero del sistema. En Linux quedan sin cifrar en
  la carpeta del usuario.

## Estructura

- `protocol/`: identidad, claves y firmas; lo comparten la app y el servidor.
- `server/`: servidor de encuentro.
- `app/lib/host/`: compartir este equipo. `input/` mueve el mouse y escribe en
  cada sistema operativo.
- `app/lib/viewer/`: controlar otro equipo, con mouse, teclado o pantalla táctil.
- `deploy/`: despliegue con Docker.

## Pendiente

Transferencia de archivos, sonido, inicio automático con el sistema y servicio de
Windows para la pantalla de bloqueo.
