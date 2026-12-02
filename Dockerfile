# The binaries are built outside of Docker, for example:
#   zig build -Dtarget=x86_64-linux-musl -Doptimize=ReleaseSafe -Dstrip=true -p dist/amd64
#   zig build -Dtarget=aarch64-linux-musl -Doptimize=ReleaseSafe -Dstrip=true -p dist/arm64
# See .github/workflows/ci.yml.

FROM --platform=$BUILDPLATFORM busybox:1.37 AS data
RUN mkdir /data

FROM scratch
ARG TARGETARCH
COPY --from=data --chown=65534:65534 /data /data
COPY dist/${TARGETARCH}/bin/zigilant /zigilant
COPY web /web
ENV ZIGILANT_PORT=8080 ZIGILANT_DATA=/data/games.json ZIGILANT_WEB=/web
USER 65534:65534
VOLUME /data
EXPOSE 8080
ENTRYPOINT ["/zigilant"]
