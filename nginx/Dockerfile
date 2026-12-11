FROM nginx:1.27-alpine

# шаблон: при старте envsubst подставляет ${DOMAIN} и пишет /etc/nginx/conf.d/default.conf
RUN rm -f /etc/nginx/conf.d/default.conf
COPY templates/default.conf.template /etc/nginx/templates/default.conf.template
