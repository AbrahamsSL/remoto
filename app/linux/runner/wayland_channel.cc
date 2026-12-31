#include "wayland_channel.h"

#include <dlfcn.h>
#include <gdk/gdk.h>
#include <glib/gstdio.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

#include <cstdint>
#include <cstring>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "../pipewire/remoto_pipewire.h"
#include "flutter_webrtc.h"
#include "flutter_webrtc/flutter_web_r_t_c_plugin.h"
#include "rtc_video_frame.h"
#include "rtc_video_source.h"

namespace {

using flutter_webrtc_plugin::FlutterWebRTCBase;
using libwebrtc::scoped_refptr;

// El complemento no ofrece crear pistas con video propio. Estos punteros a
// miembro alcanzan sus registros sin tener que mantener una copia modificada;
// por eso pubspec.yaml fija su versión exacta.
struct WebRtcAccess : FlutterWebRTCBase {
  static scoped_refptr<libwebrtc::RTCPeerConnectionFactory>& Factory(
      FlutterWebRTCBase* b) {
    return b->*(&WebRtcAccess::factory_);
  }
  static void Add(FlutterWebRTCBase* b, const std::string& id,
                  scoped_refptr<libwebrtc::RTCMediaStream> stream,
                  scoped_refptr<libwebrtc::RTCVideoTrack> track,
                  scoped_refptr<libwebrtc::RTCVideoSource> source) {
    (b->*(&WebRtcAccess::local_streams_))[id] = stream;
    (b->*(&WebRtcAccess::local_tracks_))[id] = track;
    (b->*(&WebRtcAccess::video_sources_))[id] = {source, {}};
  }
};

struct PipeWireLibrary {
  decltype(&remoto_capture_start) start = nullptr;
  decltype(&remoto_capture_stop) stop = nullptr;

  static const PipeWireLibrary& Get() {
    static const PipeWireLibrary library = [] {
      PipeWireLibrary l;
      void* handle = dlopen("libremoto_pipewire.so", RTLD_NOW | RTLD_LOCAL);
      if (!handle) {
        g_warning("Sin PipeWire: %s", dlerror());
        return l;
      }
      l.start = reinterpret_cast<decltype(l.start)>(
          dlsym(handle, "remoto_capture_start"));
      l.stop = reinterpret_cast<decltype(l.stop)>(
          dlsym(handle, "remoto_capture_stop"));
      return l;
    }();
    return library;
  }
  bool ok() const { return start && stop; }
};

struct Capture {
  std::string id;
  scoped_refptr<libwebrtc::RTCVideoSource> source;
  RemotoCapture* pipewire = nullptr;

  ~Capture() {
    if (pipewire) PipeWireLibrary::Get().stop(pipewire);
  }
};

// Vive tanto como la app.
struct State {
  std::map<std::string, std::unique_ptr<Capture>> captures;

  // Por aquí llega de Dart el descriptor de PipeWire, que un canal de Flutter
  // no puede transportar.
  int listener = -1;
  std::string directory, path;

  ~State() { CloseListener(); }

  void CloseListener() {
    if (listener >= 0) close(listener);
    listener = -1;
    if (!path.empty()) g_unlink(path.c_str());
    if (!directory.empty()) g_rmdir(directory.c_str());
    path.clear();
    directory.clear();
  }
};

FlMethodResponse* Error(const char* message) {
  return FL_METHOD_RESPONSE(
      fl_method_error_response_new("wayland", message, nullptr));
}

// Se queda con `value`.
FlMethodResponse* Success(FlValue* value) {
  g_autoptr(FlValue) owned = value;
  return FL_METHOD_RESPONSE(fl_method_success_response_new(owned));
}

// Abre un socket en una carpeta que solo este usuario puede leer.
FlMethodResponse* Listen(State* state) {
  state->CloseListener();
  g_autoptr(GError) error = nullptr;
  g_autofree gchar* directory = g_dir_make_tmp("remoto-XXXXXX", &error);
  if (!directory) return Error(error->message);
  state->directory = directory;
  const std::string path = state->directory + "/fd";

  sockaddr_un address = {};
  address.sun_family = AF_UNIX;
  if (path.size() >= sizeof(address.sun_path)) {
    state->CloseListener();
    return Error("ruta temporal demasiado larga");
  }
  memcpy(address.sun_path, path.c_str(), path.size());
  state->listener = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
  if (state->listener < 0 ||
      bind(state->listener, reinterpret_cast<sockaddr*>(&address),
           sizeof(address)) < 0) {
    state->CloseListener();
    return Error("no se pudo abrir el socket");
  }
  state->path = path;
  if (listen(state->listener, 1) < 0) {
    state->CloseListener();
    return Error("no se pudo abrir el socket");
  }
  return Success(fl_value_new_string(path.c_str()));
}

// Recibe el descriptor que Dart ya envió; nunca espera.
int ReceiveFd(State* state) {
  if (state->listener < 0) return -1;
  const int peer =
      accept4(state->listener, nullptr, nullptr, SOCK_CLOEXEC | SOCK_NONBLOCK);
  state->CloseListener();
  if (peer < 0) return -1;

  char byte;
  iovec io = {&byte, 1};
  alignas(cmsghdr) char control[CMSG_SPACE(sizeof(int))];
  msghdr message = {};
  message.msg_iov = &io;
  message.msg_iovlen = 1;
  message.msg_control = control;
  message.msg_controllen = sizeof(control);
  int fd = -1;
  if (recvmsg(peer, &message, MSG_CMSG_CLOEXEC) > 0) {
    cmsghdr* c = CMSG_FIRSTHDR(&message);
    if (c && c->cmsg_level == SOL_SOCKET && c->cmsg_type == SCM_RIGHTS &&
        c->cmsg_len == CMSG_LEN(sizeof(int))) {
      memcpy(&fd, CMSG_DATA(c), sizeof(int));
    }
  }
  close(peer);
  return fd;
}

void OnFrame(void* user, int width, int height, const uint8_t* y, int stride_y,
             const uint8_t* u, const uint8_t* v, int stride_uv) {
  static_cast<Capture*>(user)->source->OnCapturedFrame(
      libwebrtc::RTCVideoFrame::Create(width, height, y, stride_y, u, stride_uv,
                                       v, stride_uv));
}

FlMethodChannel* g_channel = nullptr;

void OnLost(void* user) {
  // Se avisa desde el hilo principal, el único que puede usar el canal.
  auto* id = new std::string(static_cast<Capture*>(user)->id);
  g_idle_add(
      [](gpointer data) -> gboolean {
        std::unique_ptr<std::string> id(static_cast<std::string*>(data));
        if (g_channel) {
          g_autoptr(FlValue) value = fl_value_new_string(id->c_str());
          fl_method_channel_invoke_method(g_channel, "lost", value, nullptr,
                                          nullptr, nullptr);
        }
        return G_SOURCE_REMOVE;
      },
      id);
}

FlMethodResponse* Start(State* state, FlValue* args) {
  // Se queda con el descriptor aunque algo falle después.
  int fd = ReceiveFd(state);
  if (fd < 0) return Error("no llegó el descriptor de PipeWire");
  const PipeWireLibrary& library = PipeWireLibrary::Get();
  FlutterWebRTCBase* webrtc = flutter_webrtc_plugin_get_shared_instance();
  if (!library.ok() || !webrtc || !WebRtcAccess::Factory(webrtc).get() ||
      fl_value_get_type(args) != FL_VALUE_TYPE_INT) {
    close(fd);
    return Error(library.ok() ? "WebRTC no está listo"
                              : "falta libpipewire-0.3 en este equipo");
  }

  auto factory = WebRtcAccess::Factory(webrtc);
  g_autofree gchar* uuid = g_uuid_string_random();
  auto capture = std::make_unique<Capture>();
  capture->id = uuid;
  capture->source = factory->CreateCustomVideoSource(
      "wayland", libwebrtc::RTCMediaConstraints::Create());
  if (!capture->source.get()) {
    close(fd);
    return Error("WebRTC no aceptó el video");
  }
  auto track = factory->CreateVideoTrack(capture->source, uuid);
  auto stream = factory->CreateStream(uuid);
  stream->AddTrack(track);

  capture->pipewire =
      library.start(fd, static_cast<uint32_t>(fl_value_get_int(args)), OnFrame,
                    OnLost, capture.get());
  if (!capture->pipewire) return Error("no se pudo conectar con PipeWire");

  WebRtcAccess::Add(webrtc, uuid, stream, track, capture->source);
  state->captures[uuid] = std::move(capture);
  return Success(fl_value_new_string(uuid));
}

FlMethodResponse* Stop(State* state, FlValue* args) {
  if (fl_value_get_type(args) == FL_VALUE_TYPE_STRING) {
    state->captures.erase(fl_value_get_string(args));
  }
  return Success(fl_value_new_null());
}

// Cuartetos: código X11, grupo, nivel y keysym.
FlMethodResponse* ReadKeymap() {
  GdkKeymap* keymap = gdk_keymap_get_for_display(gdk_display_get_default());
  std::vector<int32_t> out;
  for (guint code = 9; code < 256; code++) {
    GdkKeymapKey* keys = nullptr;
    guint* values = nullptr;
    gint n = 0;
    if (!gdk_keymap_get_entries_for_keycode(keymap, code, &keys, &values, &n)) {
      continue;
    }
    for (gint i = 0; i < n; i++) {
      guint value = values[i];
      // Algunas distribuciones usan keysyms antiguos; dejarlos en Unicode.
      const guint32 unicode = gdk_keyval_to_unicode(value);
      if (unicode > 0xff) value = 0x01000000 | unicode;
      out.insert(out.end(), {static_cast<int32_t>(code), keys[i].group,
                             keys[i].level, static_cast<int32_t>(value)});
    }
    g_free(keys);
    g_free(values);
  }
  return Success(fl_value_new_int32_list(out.data(), out.size()));
}

void OnCall(FlMethodChannel*, FlMethodCall* call, gpointer data) {
  auto* state = static_cast<State*>(data);
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (g_str_equal(method, "listen")) {
    response = Listen(state);
  } else if (g_str_equal(method, "start")) {
    response = Start(state, args);
  } else if (g_str_equal(method, "stop")) {
    response = Stop(state, args);
  } else if (g_str_equal(method, "keymap")) {
    response = ReadKeymap();
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond(call, response, &error)) {
    g_warning("Wayland: %s", error->message);
  }
}

void DestroyState(gpointer data) { delete static_cast<State*>(data); }

}  // namespace

void wayland_channel_register(FlBinaryMessenger* messenger) {
  wayland_channel_unregister();
  auto* state = new State;
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_channel = fl_method_channel_new(messenger, "cl.remoto/wayland",
                                    FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(g_channel, OnCall, state,
                                            DestroyState);
}

void wayland_channel_unregister() {
  if (g_channel == nullptr) return;
  FlMethodChannel* channel = g_channel;
  g_channel = nullptr;
  fl_method_channel_set_method_call_handler(channel, nullptr, nullptr, nullptr);
  g_object_unref(channel);
}
