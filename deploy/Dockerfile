# Compila la versión web y el servidor. Contexto: la raíz del repositorio.
FROM debian:bookworm-slim AS build
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl git unzip xz-utils && rm -rf /var/lib/apt/lists/*
ARG FLUTTER_VERSION=3.50.4
ARG FLUTTER_SHA256=42e2c5ae1fb14b1653570b17d5f7b30d11cc3fb412d03e695ef8150bb8abf468
RUN curl -fsSo /tmp/f.tar.xz "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${FLUTTER_VERSION}-stable.tar.xz" \
 && echo "${FLUTTER_SHA256}  /tmp/f.tar.xz" | sha256sum -c \
 && tar xf /tmp/f.tar.xz -C /opt && rm /tmp/f.tar.xz \
 && git config --global --add safe.directory /opt/flutter
ENV PATH=/opt/flutter/bin/cache/dart-sdk/bin:/opt/flutter/bin:$PATH
WORKDIR /src
COPY . .
RUN cd app && flutter build web --release --no-web-resources-cdn --no-wasm-dry-run
RUN cd server && dart pub get && dart compile exe bin/server.dart -o /remoto-server

FROM debian:bookworm-slim
COPY --from=build /remoto-server /usr/local/bin/remoto-server
COPY --from=build /src/app/build/web /srv/web
ENV WEB_ROOT=/srv/web PORT=8080
USER nobody
EXPOSE 8080
CMD ["remoto-server"]
