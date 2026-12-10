# Build goat with the toolchain required by its pinned release.
FROM golang:1.27.3-alpine3.23 AS goat-build

ENV CGO_ENABLED=0
ENV GODEBUG="netdns=go"
ENV GOTOOLCHAIN=local
WORKDIR /tmp
RUN apk add --no-cache git
RUN git clone https://github.com/bluesky-social/goat.git && cd goat && git checkout v0.2.7 && go build -o /tmp/goat-build .

# protoimsg: build @atproto/pds (and the oauth-provider packages it uses) from
# our atproto fork, then pack them as tarballs for the service stage.
FROM node:24.22.1-alpine3.23 AS atproto-build

RUN corepack enable
RUN apk add --no-cache git python3 py3-setuptools make g++

WORKDIR /atproto
# ATPROTO_BRANCH picks the fork branch; CACHE_BUST invalidates the clone layer.
ARG ATPROTO_BRANCH=main
ARG CACHE_BUST=1
RUN git clone --depth 1 --branch ${ATPROTO_BRANCH} https://github.com/grishaLR/atproto.git .
RUN corepack prepare --activate
RUN pnpm install --frozen-lockfile
RUN pnpm --filter @atproto/pds... run build
RUN cd packages/pds && pnpm pack --pack-destination /tmp
RUN cd packages/oauth/oauth-provider && pnpm pack --pack-destination /tmp
RUN cd packages/oauth/oauth-provider-ui && pnpm pack --pack-destination /tmp

# NOTE there is an additional build stage below that should match
FROM node:24.22.1-alpine3.23 AS build

RUN corepack enable

# Move files into the image and install
WORKDIR /app
COPY ./service ./

# protoimsg: swap the npm @atproto/pds for our fork's tarballs. The lockfile
# pins the npm versions, so it is dropped and regenerated here.
COPY --from=atproto-build /tmp/atproto-pds-*.tgz /tmp/
COPY --from=atproto-build /tmp/atproto-oauth-provider-*.tgz /tmp/
COPY --from=atproto-build /tmp/atproto-oauth-provider-ui-*.tgz /tmp/
RUN PDS_TARBALL=$(ls /tmp/atproto-pds-*.tgz | head -1) && \
    OAUTH_TARBALL=$(ls /tmp/atproto-oauth-provider-[0-9]*.tgz | head -1) && \
    UI_TARBALL=$(ls /tmp/atproto-oauth-provider-ui-*.tgz | head -1) && \
    node -e " \
      const fs = require('fs'); \
      const pkg = JSON.parse(fs.readFileSync('package.json', 'utf8')); \
      pkg.dependencies['@atproto/pds'] = 'file:${PDS_TARBALL}'; \
      pkg.pnpm = pkg.pnpm || {}; \
      pkg.pnpm.overrides = pkg.pnpm.overrides || {}; \
      pkg.pnpm.overrides['@atproto/oauth-provider'] = 'file:${OAUTH_TARBALL}'; \
      pkg.pnpm.overrides['@atproto/oauth-provider-ui'] = 'file:${UI_TARBALL}'; \
      fs.writeFileSync('package.json', JSON.stringify(pkg, null, 2) + '\n'); \
    " && \
    rm -f pnpm-lock.yaml
RUN corepack prepare --activate
RUN pnpm install --production > /dev/null

# Uses assets from build stage to reduce build size
FROM node:24.22.1-alpine3.23

RUN apk add --update dumb-init

# Pick up CA bundle updates without waiting for an upstream node image rebuild
RUN apk upgrade --no-cache ca-certificates-bundle

# Avoid zombie processes, handle signal forwarding
ENTRYPOINT ["dumb-init", "--"]

WORKDIR /app
COPY --from=build /app /app
COPY --from=goat-build /tmp/goat-build /usr/local/bin/goat

EXPOSE 3000
ENV PDS_PORT=3000
ENV NODE_ENV=production
ENV PDS_SPACES_MIGRATION_JITTER_WINDOW_MS=0
# potential perf issues w/ io_uring on this version of node
ENV UV_USE_IO_URING=0

CMD ["node", "--enable-source-maps", "index.ts"]

LABEL org.opencontainers.image.source=https://github.com/grishaLR/pds
LABEL org.opencontainers.image.description="protoimsg AT Protocol PDS"
LABEL org.opencontainers.image.licenses=MIT

# Indicates that the bundled @atproto/pds exposes "./telemetry", so operators who
# want metrics can load the OTel SDK with
# NODE_OPTIONS=--import=@atproto/pds/telemetry in pds.env (see monitoring/).
LABEL social.bsky.pds.telemetry="otel"
