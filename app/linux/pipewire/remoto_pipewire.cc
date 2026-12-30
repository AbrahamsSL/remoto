#include "remoto_pipewire.h"

#include <pipewire/pipewire.h>
#include <spa/buffer/meta.h>
#include <spa/param/video/format-utils.h>
#include <unistd.h>

#include <algorithm>
#include <vector>

namespace {

constexpr int kMaxFps = 30;
// El escritorio solo manda cuadros cuando algo cambia. Repetir el último
// permite que quien se conecta, o pierde datos, recupere la imagen.
constexpr int kRepeatMs = 250;

// BT.601 de rango limitado, con enteros de 8 bits de fracción.
inline uint8_t Luma(int r, int g, int b) {
  return static_cast<uint8_t>(((66 * r + 129 * g + 25 * b + 128) >> 8) + 16);
}

}  // namespace

struct RemotoCapture {
  pw_thread_loop* loop = nullptr;
  pw_context* context = nullptr;
  pw_core* core = nullptr;
  pw_stream* stream = nullptr;
  spa_source* timer = nullptr;
  spa_hook stream_hook = {};
  spa_hook core_hook = {};

  RemotoFrameCallback on_frame = nullptr;
  RemotoLostCallback on_lost = nullptr;
  void* user = nullptr;
  bool lost = false;

  int width = 0, height = 0;
  int red = 2, blue = 0;  // posición de cada canal en el píxel

  std::vector<uint8_t> i420;
  int frame_width = 0, frame_height = 0;
  bool fresh = false;

  void Lost() {
    if (lost) return;
    lost = true;
    on_lost(user);
  }

  void Send() {
    const int half = (frame_width + 1) / 2;
    const uint8_t* y = i420.data();
    const uint8_t* u = y + static_cast<size_t>(frame_width) * frame_height;
    const uint8_t* v = u + static_cast<size_t>(half) * ((frame_height + 1) / 2);
    on_frame(user, frame_width, frame_height, y, frame_width, u, v, half);
  }

  void Convert(const uint8_t* src, int stride) {
    const int w = width, h = height, half = (w + 1) / 2;
    const size_t luma = static_cast<size_t>(w) * h;
    const size_t chroma = static_cast<size_t>(half) * ((h + 1) / 2);
    i420.resize(luma + 2 * chroma);
    uint8_t* y = i420.data();
    uint8_t* u = y + luma;
    uint8_t* v = u + chroma;
    const int ri = red, bi = blue;
    for (int row = 0; row < h; row++) {
      const uint8_t* p = src + static_cast<ptrdiff_t>(row) * stride;
      uint8_t* out = y + static_cast<size_t>(row) * w;
      for (int x = 0; x < w; x++) {
        out[x] = Luma(p[4 * x + ri], p[4 * x + 1], p[4 * x + bi]);
      }
    }
    for (int row = 0; row < h; row += 2) {
      const uint8_t* p = src + static_cast<ptrdiff_t>(row) * stride;
      const uint8_t* q = row + 1 < h ? p + stride : p;
      uint8_t* out_u = u + static_cast<size_t>(row / 2) * half;
      uint8_t* out_v = v + static_cast<size_t>(row / 2) * half;
      for (int x = 0; x < half; x++) {
        const int a = 8 * x, b = std::min(8 * x + 4, 4 * (w - 1));
        const int r = p[a + ri] + p[b + ri] + q[a + ri] + q[b + ri];
        const int g = p[a + 1] + p[b + 1] + q[a + 1] + q[b + 1];
        const int l = p[a + bi] + p[b + bi] + q[a + bi] + q[b + bi];
        out_u[x] =
            static_cast<uint8_t>(((-38 * r - 74 * g + 112 * l + 512) >> 10) + 128);
        out_v[x] =
            static_cast<uint8_t>(((112 * r - 94 * g - 18 * l + 512) >> 10) + 128);
      }
    }
    frame_width = w;
    frame_height = h;
  }

  void Process() {
    // Solo interesa el más reciente.
    pw_buffer* latest = nullptr;
    while (pw_buffer* next = pw_stream_dequeue_buffer(stream)) {
      if (latest) pw_stream_queue_buffer(stream, latest);
      latest = next;
    }
    if (!latest) return;
    if (Usable(latest->buffer)) {
      const spa_data& d = latest->buffer->datas[0];
      const int stride = d.chunk->stride ? d.chunk->stride : width * 4;
      Convert(static_cast<const uint8_t*>(d.data) + d.chunk->offset, stride);
      fresh = true;
      Send();
    }
    pw_stream_queue_buffer(stream, latest);
  }

  bool Usable(spa_buffer* b) const {
    if (width == 0 || b->n_datas == 0) return false;
    const spa_data& d = b->datas[0];
    if (!d.data || d.chunk->size == 0 ||
        (d.chunk->flags & SPA_CHUNK_FLAG_CORRUPTED)) {
      return false;
    }
    auto* header = static_cast<spa_meta_header*>(
        spa_buffer_find_meta_data(b, SPA_META_Header, sizeof(spa_meta_header)));
    if (header && (header->flags & SPA_META_HEADER_FLAG_CORRUPTED)) {
      return false;
    }
    // Nunca leer fuera de la memoria compartida, diga lo que diga el emisor.
    const int64_t stride = d.chunk->stride ? d.chunk->stride : width * 4;
    const int64_t end = d.chunk->offset + stride * (height - 1) + width * 4;
    return stride >= width * 4 && end <= static_cast<int64_t>(d.maxsize);
  }

  void FormatChanged(const spa_pod* param) {
    spa_video_info_raw info = {};
    if (spa_format_video_raw_parse(param, &info) < 0) return;
    if (info.size.width == 0 || info.size.height == 0 ||
        info.size.width > 16384 || info.size.height > 16384) {
      return;
    }
    width = static_cast<int>(info.size.width);
    height = static_cast<int>(info.size.height);
    const bool bgr = info.format == SPA_VIDEO_FORMAT_BGRx ||
                     info.format == SPA_VIDEO_FORMAT_BGRA;
    red = bgr ? 2 : 0;
    blue = bgr ? 0 : 2;

    uint8_t storage[1024];
    spa_pod_builder b = SPA_POD_BUILDER_INIT(storage, sizeof(storage));
    const spa_pod* params[2];
    // Memoria normal: sin DMA-BUF no hace falta OpenGL para leerla.
    params[0] = static_cast<const spa_pod*>(spa_pod_builder_add_object(
        &b, SPA_TYPE_OBJECT_ParamBuffers, SPA_PARAM_Buffers,
        SPA_PARAM_BUFFERS_buffers, SPA_POD_CHOICE_RANGE_Int(4, 2, 8),
        SPA_PARAM_BUFFERS_dataType,
        SPA_POD_CHOICE_FLAGS_Int((1 << SPA_DATA_MemFd) | (1 << SPA_DATA_MemPtr))));
    params[1] = static_cast<const spa_pod*>(spa_pod_builder_add_object(
        &b, SPA_TYPE_OBJECT_ParamMeta, SPA_PARAM_Meta, SPA_PARAM_META_type,
        SPA_POD_Id(SPA_META_Header), SPA_PARAM_META_size,
        SPA_POD_Int(sizeof(spa_meta_header))));
    pw_stream_update_params(stream, params, 2);
  }
};

namespace {

RemotoCapture* Self(void* data) { return static_cast<RemotoCapture*>(data); }

void OnProcess(void* data) { Self(data)->Process(); }

void OnParam(void* data, uint32_t id, const spa_pod* param) {
  if (param && id == SPA_PARAM_Format) Self(data)->FormatChanged(param);
}

void OnState(void* data, pw_stream_state, pw_stream_state state,
             const char* error) {
  if (state == PW_STREAM_STATE_ERROR || state == PW_STREAM_STATE_UNCONNECTED) {
    if (error) pw_log_warn("remoto: %s", error);
    Self(data)->Lost();
  }
}

void OnCoreError(void* data, uint32_t id, int, int, const char*) {
  if (id == PW_ID_CORE) Self(data)->Lost();
}

void OnTimer(void* data, uint64_t) {
  RemotoCapture* c = Self(data);
  if (!c->fresh && c->frame_width > 0 && !c->lost) c->Send();
  c->fresh = false;
}

pw_stream_events StreamEvents() {
  pw_stream_events e = {};
  e.version = PW_VERSION_STREAM_EVENTS;
  e.state_changed = OnState;
  e.param_changed = OnParam;
  e.process = OnProcess;
  return e;
}

pw_core_events CoreEvents() {
  pw_core_events e = {};
  e.version = PW_VERSION_CORE_EVENTS;
  e.error = OnCoreError;
  return e;
}

const pw_stream_events kStreamEvents = StreamEvents();
const pw_core_events kCoreEvents = CoreEvents();

bool Connect(RemotoCapture* c, int fd, uint32_t node) {
  c->context =
      pw_context_new(pw_thread_loop_get_loop(c->loop), nullptr, 0);
  if (!c->context) {
    close(fd);
    return false;
  }
  c->core = pw_context_connect_fd(c->context, fd, nullptr, 0);
  if (!c->core) return false;
  pw_core_add_listener(c->core, &c->core_hook, &kCoreEvents, c);

  c->stream = pw_stream_new(
      c->core, "remoto",
      pw_properties_new(PW_KEY_MEDIA_TYPE, "Video", PW_KEY_MEDIA_CATEGORY,
                        "Capture", PW_KEY_MEDIA_ROLE, "Screen", nullptr));
  if (!c->stream) return false;
  pw_stream_add_listener(c->stream, &c->stream_hook, &kStreamEvents, c);

  uint8_t storage[1024];
  spa_pod_builder b = SPA_POD_BUILDER_INIT(storage, sizeof(storage));
  const spa_rectangle size = SPA_RECTANGLE(1920, 1080);
  const spa_rectangle min_size = SPA_RECTANGLE(1, 1);
  const spa_rectangle max_size = SPA_RECTANGLE(16384, 16384);
  const spa_fraction any = SPA_FRACTION(0, 1);
  const spa_fraction fastest = SPA_FRACTION(1000, 1);
  const spa_fraction rate = SPA_FRACTION(kMaxFps, 1);
  const spa_pod* params[1] = {static_cast<const spa_pod*>(
      spa_pod_builder_add_object(
          &b, SPA_TYPE_OBJECT_Format, SPA_PARAM_EnumFormat,
          SPA_FORMAT_mediaType, SPA_POD_Id(SPA_MEDIA_TYPE_video),
          SPA_FORMAT_mediaSubtype, SPA_POD_Id(SPA_MEDIA_SUBTYPE_raw),
          SPA_FORMAT_VIDEO_format,
          SPA_POD_CHOICE_ENUM_Id(5, SPA_VIDEO_FORMAT_BGRx,
                                 SPA_VIDEO_FORMAT_BGRx, SPA_VIDEO_FORMAT_BGRA,
                                 SPA_VIDEO_FORMAT_RGBx, SPA_VIDEO_FORMAT_RGBA),
          SPA_FORMAT_VIDEO_size,
          SPA_POD_CHOICE_RANGE_Rectangle(&size, &min_size, &max_size),
          // 0 es "cuando haya cambios", lo que ofrecen los escritorios.
          SPA_FORMAT_VIDEO_framerate,
          SPA_POD_CHOICE_RANGE_Fraction(&any, &any, &fastest),
          SPA_FORMAT_VIDEO_maxFramerate,
          SPA_POD_CHOICE_RANGE_Fraction(&rate, &any, &rate)))};
  if (pw_stream_connect(c->stream, PW_DIRECTION_INPUT, node,
                        static_cast<pw_stream_flags>(
                            PW_STREAM_FLAG_AUTOCONNECT |
                            PW_STREAM_FLAG_MAP_BUFFERS),
                        params, 1) < 0) {
    return false;
  }

  c->timer = pw_loop_add_timer(pw_thread_loop_get_loop(c->loop), OnTimer, c);
  if (!c->timer) return false;
  timespec interval = {0, kRepeatMs * 1000000L};
  pw_loop_update_timer(pw_thread_loop_get_loop(c->loop), c->timer, &interval,
                       &interval, false);
  return true;
}

}  // namespace

RemotoCapture* remoto_capture_start(int fd, uint32_t node,
                                    RemotoFrameCallback on_frame,
                                    RemotoLostCallback on_lost, void* user) {
  pw_init(nullptr, nullptr);
  auto* c = new RemotoCapture;
  c->on_frame = on_frame;
  c->on_lost = on_lost;
  c->user = user;
  c->loop = pw_thread_loop_new("remoto-pantalla", nullptr);
  if (!c->loop) {
    close(fd);
    delete c;
    return nullptr;
  }
  pw_thread_loop_lock(c->loop);
  const bool ok =
      Connect(c, fd, node) && pw_thread_loop_start(c->loop) >= 0;
  pw_thread_loop_unlock(c->loop);
  if (!ok) {
    remoto_capture_stop(c);
    return nullptr;
  }
  return c;
}

void remoto_capture_stop(RemotoCapture* c) {
  if (!c) return;
  pw_thread_loop_stop(c->loop);
  c->lost = true;  // cerrar no es perder el video
  if (c->timer) {
    pw_loop_destroy_source(pw_thread_loop_get_loop(c->loop), c->timer);
  }
  if (c->stream) pw_stream_destroy(c->stream);
  if (c->core) pw_core_disconnect(c->core);
  if (c->context) pw_context_destroy(c->context);
  pw_thread_loop_destroy(c->loop);
  delete c;
}
