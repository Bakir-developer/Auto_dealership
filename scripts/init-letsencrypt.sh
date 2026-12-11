#!/usr/bin/env bash
# Первое получение сертификата Let's Encrypt (запускать один раз на сервере из корня проекта).
# Если выпуск сертификата упал (DNS, лимиты) — исправьте причину и запустите скрипт ещё раз.
# 1) временный self-signed сертификат, чтобы nginx смог стартовать на 443;
# 2) certbot certonly --webroot через уже запущенный nginx (порт 80);
# 3) перезагрузка nginx с настоящим сертификатом.
# Пробный запуск без лимитов Let's Encrypt: STAGING=1 bash scripts/init-letsencrypt.sh
set -euo pipefail

cd "$(dirname "$0")/.."

# только продакшн-файл: docker-compose.override.yml (dev) не подхватывается, даже без COMPOSE_FILE в .env
compose() {
    docker compose -f docker-compose.yml "$@"
}

env_value() {
    grep -E "^$1=" .env | tail -n 1 | cut -d= -f2- | tr -d '\r' | sed -e "s/^[\"']//" -e "s/[\"']\$//"
}

DOMAIN="$(env_value DOMAIN)"
EMAIL="$(env_value LETSENCRYPT_EMAIL)"
STAGING="${STAGING:-0}"

if [ -z "$DOMAIN" ] || [ -z "$EMAIL" ]; then
    echo "Заполните DOMAIN и LETSENCRYPT_EMAIL в .env" >&2
    exit 1
fi
if ! [[ "$DOMAIN" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$ ]] || ! [[ "$EMAIL" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+$ ]]; then
    echo "DOMAIN или LETSENCRYPT_EMAIL в .env имеют недопустимый формат" >&2
    exit 1
fi

LIVE_PATH="/etc/letsencrypt/live/$DOMAIN"
mkdir -p certbot/conf certbot/www media

if [ -d "certbot/conf/live/$DOMAIN" ]; then
    read -r -p "Сертификат для $DOMAIN уже есть. Перевыпустить? (y/N) " answer || answer=""
    if [ "$answer" != "y" ] && [ "$answer" != "Y" ]; then
        exit 0
    fi
fi

echo "### Временный self-signed сертификат для $DOMAIN"
compose run --rm --entrypoint sh certbot -c "mkdir -p $LIVE_PATH && \
    openssl req -x509 -nodes -newkey rsa:2048 -days 1 \
    -keyout $LIVE_PATH/privkey.pem -out $LIVE_PATH/fullchain.pem -subj /CN=localhost"

echo "### Запуск nginx (и зависимостей: db, fast_web)"
compose up -d --build nginx

echo "### Удаление временного сертификата"
compose run --rm --entrypoint sh certbot -c "rm -r -f /etc/letsencrypt/live/$DOMAIN \
    /etc/letsencrypt/archive/$DOMAIN /etc/letsencrypt/renewal/$DOMAIN.conf"

staging_arg=""
if [ "$STAGING" != "0" ]; then
    staging_arg="--staging"
fi

echo "### Запрос сертификата Let's Encrypt для $DOMAIN"
compose run --rm --entrypoint certbot certbot certonly --webroot -w /var/www/certbot $staging_arg \
    -d "$DOMAIN" --email "$EMAIL" --rsa-key-size 4096 --agree-tos --no-eff-email --non-interactive

echo "### Перезагрузка nginx"
compose exec nginx nginx -s reload

echo "### Готово: https://$DOMAIN"
