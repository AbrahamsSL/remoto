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
