# syntax=docker/dockerfile:1

# Zig cross-compiles, so this stage runs on the build machine for every
# platform of the image.
FROM --platform=$BUILDPLATFORM alpine:3.21 AS build
RUN apk add --no-cache curl minisign xz
WORKDIR /src
COPY build.zig build.zig.zon LICENSE ./
COPY src src
COPY web web
COPY docker/build.sh /usr/local/bin/build-zigilant
ARG TARGETARCH
# Locked: the builds for both platforms run at the same time and would
# otherwise unpack Zig into the same place together.
RUN --mount=type=cache,target=/opt/zig,sharing=locked \
    --mount=type=cache,target=/root/.cache/zig \
    sh /usr/local/bin/build-zigilant && mkdir /data

FROM scratch
COPY --from=build --chown=65534:65534 /data /data
COPY --from=build /out/bin/zigilant /zigilant
COPY web /web
ENV ZIGILANT_PORT=8080 ZIGILANT_DATA=/data/games.json ZIGILANT_WEB=/web
USER 65534:65534
VOLUME /data
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=10s --start-period=5s CMD ["/zigilant", "--health"]
ENTRYPOINT ["/zigilant"]
