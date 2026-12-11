# The Cloud Run image: the self-hosted server image (the repository's Dockerfile, target `server`) plus Caddy on $PORT
# and the scripts that keep /data in a Cloud Storage bucket while the service scales to zero.
#
#   docker build --target server --build-arg ENGINES="@anthropic-ai/claude-code @openai/codex" -t omb-server .
#   docker build -f deploy/cloudrun/Dockerfile --build-arg BASE=omb-server -t omb-cloudrun .
ARG BASE=omb-server
FROM caddy:2.10.2 AS edge
# A plain copy drops the official binary's privileged-port file capability, which a non-root exec may refuse.
RUN cp /usr/bin/caddy /caddy

FROM ${BASE}
USER root
RUN apt-get update \
  && apt-get install -y --no-install-recommends rsync \
  && rm -rf /var/lib/apt/lists/* \
  && install -d -o maus -g maus /run/openmausbot \
  && install -d -m 0755 /app/cloudrun
COPY --from=edge /caddy /usr/local/bin/caddy
COPY --chmod=0644 deploy/cloudrun/Caddyfile /app/cloudrun/Caddyfile
COPY --chmod=0755 deploy/cloudrun/entrypoint.sh /app/cloudrun/entrypoint.sh
# The bucket's mount options in service.yaml name this uid and gid.
RUN test "$(id -u maus):$(id -g maus)" = "1001:1001" \
  && PORT=8080 caddy validate --config /app/cloudrun/Caddyfile --adapter caddyfile
ENV OMB_TUNNEL_SOCKET=/run/openmausbot/http.sock \
    OMB_WEBHOOK_SOCKET=/run/openmausbot/hooks.sock \
    OMB_PORT=8799 \
    OMB_WEBHOOK_PORT=8800 \
    OMB_DISABLE_COMPUTERS=1
USER maus
EXPOSE 8080
HEALTHCHECK NONE
ENTRYPOINT ["/usr/bin/tini", "-s", "--"]
CMD ["/app/cloudrun/entrypoint.sh"]
