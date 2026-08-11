# Stage 1: download the official Xonotic release and keep only what a
# dedicated server needs (the data pk3s + the linux64 dedicated binary).
FROM debian:bookworm-slim AS download

RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl unzip \
 && rm -rf /var/lib/apt/lists/*

ARG XONOTIC_VERSION=0.8.6
RUN curl -fSL -o /tmp/xonotic.zip "https://dl.xonotic.org/xonotic-${XONOTIC_VERSION}.zip" \
 && unzip -q /tmp/xonotic.zip -d /tmp \
 && rm /tmp/xonotic.zip

# Stage 2: runtime image. curl is needed by the entrypoint to talk to the
# Agones SDK sidecar over localhost HTTP.
FROM debian:bookworm-slim

RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --create-home --shell /usr/sbin/nologin xonotic

COPY --from=download /tmp/Xonotic/data /xonotic/data
COPY --from=download /tmp/Xonotic/key_0.d0pk /xonotic/key_0.d0pk
COPY --from=download /tmp/Xonotic/xonotic-linux64-dedicated /xonotic/xonotic-linux64-dedicated

# Xonotic reads configs from the user dir's data directory.
COPY server.cfg /home/xonotic/.xonotic/data/server.cfg
COPY entrypoint.sh /entrypoint.sh

RUN chmod +x /entrypoint.sh /xonotic/xonotic-linux64-dedicated \
 && chown -R xonotic:xonotic /home/xonotic

USER xonotic
WORKDIR /xonotic

# The game listens on UDP 26000 inside the container. Agones maps a dynamic
# host port (7000-8000) on the node to this container port.
EXPOSE 26000/udp

ENTRYPOINT ["/entrypoint.sh"]
