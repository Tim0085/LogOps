# 在独立阶段用基础镜像自带的工具检查两份配置。断网构建，不下载包。
FROM nginx:1.28.0-alpine AS verify
ARG APP_PORT
COPY conf/*.conf.template /opt/logops/
COPY course/ /srv/course/
COPY ui/type.css /srv/course/type.css
# 构建上下文可能由 umask 077 克隆，运行时 nginx 需要读取镜像内的模板和静态文件。
RUN set -eu; chmod -R a+rX /opt/logops /srv/course; test -s /srv/course/index.html; test -s /srv/course/type.css; \
    test -s /srv/course/gateway.html; \
    envsubst '$APP_PORT' < /opt/logops/nginx.conf.template > /tmp/nginx.conf; \
    for role in site web; do \
        envsubst '$APP_PORT' < /opt/logops/$role.conf.template > /tmp/service.conf; \
        nginx -t -c /tmp/nginx.conf; \
    done

FROM nginx:1.28.0-alpine

ARG APP_PORT
ARG APP_UID
ARG APP_GID
# 宿主能读写日志，容器内 whoami 仍显示 nginx。
RUN test "$APP_UID" -gt 0 && test "$APP_GID" -gt 0 && test "$APP_PORT" -ge 1024 \
 && sed -i "s/^nginx:[^:]*:[0-9]*:[0-9]*:/nginx:x:$APP_UID:$APP_GID:/" /etc/passwd \
 && sed -i "s/^nginx:[^:]*:[0-9]*:/nginx:x:$APP_GID:/" /etc/group \
 && mkdir -p /srv/logs /srv/public \
 && chown nginx:nginx /srv/logs /srv/public

COPY --from=verify /opt/logops/ /opt/logops/
COPY --from=verify /srv/course/ /srv/course/
COPY --from=verify /srv/course/checklist.txt /srv/materials/checklist.txt
COPY ui/licenses/ /usr/share/licenses/logops/
RUN chmod -R a+rX /usr/share/licenses/logops
ENV APP_PORT=${APP_PORT} ROLE=web TZ=CST-8
EXPOSE ${APP_PORT}
USER nginx
HEALTHCHECK --interval=5s --timeout=3s --retries=6 \
  CMD wget -q -T 2 -O - "http://127.0.0.1:$APP_PORT/healthz" | grep -Fqx "$ROLE ok" || exit 1

# 只替换端口，保留 nginx 自己的 $uri、$status 等变量。
ENTRYPOINT ["/bin/sh","-ec"]
CMD ["envsubst '$APP_PORT' < /opt/logops/nginx.conf.template > /tmp/nginx.conf; envsubst '$APP_PORT' < /opt/logops/$ROLE.conf.template > /tmp/service.conf; exec nginx -c /tmp/nginx.conf -g 'daemon off;'"]
