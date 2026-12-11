# Деплой на AWS EC2 (Ubuntu 24.04, docker compose, nginx, Let's Encrypt)

Один сервер. Сервисы из `docker-compose.yml`: `db` (PostgreSQL 16), `fast_web` (FastAPI, один процесс
uvicorn), `nginx` (80/443), `certbot` (продление сертификата). Наружу открыты только 80 и 443.

## 1. Сервер в AWS

1. EC2 → Launch instance: **Ubuntu Server 24.04 LTS**, минимум `t3.small` (2 ГБ RAM), диск от 20 ГБ (gp3).
2. **Security group** (входящие правила):

   | Порт | Протокол | Источник | Зачем |
   |---|---|---|---|
   | 22 | TCP | только ваш IP (`x.x.x.x/32`) | SSH |
   | 80 | TCP | `0.0.0.0/0`, `::/0` | Let's Encrypt (HTTP-01) и редирект на HTTPS |
   | 443 | TCP | `0.0.0.0/0`, `::/0` | HTTPS |

   Порт 5432 и 8000 **не открывать**.
3. **Elastic IP** → привязать к инстансу (иначе IP меняется после перезапуска).
4. У регистратора домена: **A-запись** `example.kg` → Elastic IP. Дождаться, пока
   `dig +short example.kg` вернёт этот IP: без этого сертификат не выпустится.

## 2. Установка Docker

```bash
ssh -i key.pem ubuntu@<elastic-ip>

sudo apt-get update && sudo apt-get upgrade -y
sudo apt-get install -y ca-certificates curl git
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] \
  https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
  | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
sudo apt-get update
sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

sudo usermod -aG docker ubuntu
exit   # перелогиниться, чтобы группа docker применилась
```

Проверка: `docker run --rm hello-world` и `docker compose version`.

## 3. Код и настройки

```bash
cd ~
git clone <url-репозитория> Auto_salon
cd Auto_salon
mkdir -p media/car_images media/trade_in_images   # владелец ubuntu (uid 1000) = пользователь app в контейнере

cp .env.example .env
chmod 600 .env
nano .env
```

В `.env` обязательно:

- `COMPOSE_FILE=docker-compose.yml` — раскомментировать. Иначе на сервере подхватится
  `docker-compose.override.yml` (dev-режим: `--reload`, открытые порты).
- `DOMAIN`, `LETSENCRYPT_EMAIL`.
- `POSTGRES_USER`, `POSTGRES_PASSWORD` (только буквы и цифры: `openssl rand -hex 24`), `POSTGRES_DB`.
- `SECRET_KEY` — `python3 -c "import secrets; print(secrets.token_urlsafe(48))"`.
- `ADMIN_USERNAME`, `ADMIN_EMAIL`, `ADMIN_PHONE`, `ADMIN_PASSWORD` — первый администратор. Они передаются
  только в одноразовый сервис `seed`, в окружение работающего `fast_web` не попадают.
- `DOCS_ENABLED=false` — `/docs`, `/redoc`, `/openapi.json` в проде закрыты.

## 4. Первый запуск и сертификат

```bash
STAGING=1 bash scripts/init-letsencrypt.sh   # пробный прогон на тестовом сервере Let's Encrypt (без лимитов)
bash scripts/init-letsencrypt.sh             # боевой сертификат (на вопрос о перевыпуске ответить y)
```

Скрипт создаёт временный self-signed сертификат, поднимает `nginx` вместе с `db` и `fast_web`,
получает сертификат через `certbot certonly --webroot` и перезагружает nginx. Скрипты всегда работают
с `docker-compose.yml` (dev-override не подхватывают). Если выпуск упал (DNS ещё не обновился,
лимит Let's Encrypt) — исправьте причину и запустите скрипт ещё раз.

```bash
docker compose up -d                       # поднять certbot (продление) и всё остальное
docker compose ps                          # все сервисы running / healthy
docker compose logs -f fast_web            # «Running upgrade ... initial», «Application startup complete»
```

Миграции применяются автоматически при каждом старте `fast_web` (`docker/entrypoint.sh` →
`alembic upgrade head`). Вручную: `docker compose exec fast_web alembic upgrade head`.

## 5. Первый администратор

```bash
docker compose run --rm seed
```

После этого `ADMIN_PASSWORD` из `.env` можно удалить.

Проверка: `https://<DOMAIN>/health` → `{"status":"ok"}`, `https://<DOMAIN>/admin` — вход админа.

## 6. Сертификат: продление

Контейнер `certbot` раз в 12 часов выполняет `certbot renew` (обновляет сертификаты, которым осталось
меньше 30 дней), `nginx` раз в 6 часов перечитывает конфиг. Проверка: `docker compose run --rm --entrypoint certbot certbot renew --dry-run`.

## 7. Бэкапы

```bash
bash scripts/backup_db.sh       # pg_dump -Fc в ./backups/auto_salon_YYYYmmdd_HHMMSS.dump
crontab -e
# ежедневно в 03:00, хранить 14 дней:
0 3 * * * cd /home/ubuntu/Auto_salon && bash scripts/backup_db.sh >> /home/ubuntu/backup_db.log 2>&1
```

Бэкапы лежат на том же сервере — регулярно копируйте их наружу (например, `aws s3 cp` в бакет
или `scp` на другую машину). Загруженные фото — в `./media`, их тоже копировать.

Восстановление (затирает текущие данные):

```bash
docker compose stop fast_web
docker compose exec -T db sh -c 'pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" --clean --if-exists' \
  < backups/auto_salon_YYYYmmdd_HHMMSS.dump
docker compose start fast_web
```

## 8. Обновление версии

```bash
cd ~/Auto_salon
bash scripts/backup_db.sh                  # всегда бэкап перед обновлением
git pull
docker compose up -d --build               # пересобрать и перезапустить; миграции применятся сами
docker compose logs --tail=50 fast_web
docker image prune -f                      # удалить старые образы
```

## 9. Откат

1. Если новая версия добавила миграции — сначала откатить их, пока в контейнере работает новый код
   (только он знает, как их откатить):
   ```bash
   docker compose exec fast_web alembic history | head
   docker compose exec fast_web alembic downgrade <ревизия-предыдущей-версии>
   ```
   Если миграция удаляла данные, откат миграции их не вернёт: восстанавливать из бэкапа (раздел 7).
2. Вернуть код на предыдущий коммит/тег:
   ```bash
   git log --oneline -5
   git checkout <предыдущий-коммит>
   ```
3. `docker compose up -d --build`.

## 10. Полезное

| Задача | Команда |
|---|---|
| Статус | `docker compose ps` |
| Логи | `docker compose logs -f fast_web` / `nginx` / `db` |
| Перезапуск приложения | `docker compose restart fast_web` |
| psql | `docker compose exec db sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB"'` |
| Текущая миграция | `docker compose exec fast_web alembic current` |
| Проверка конфига nginx | `docker compose exec nginx nginx -t` |

Логи контейнеров ограничены: json-file, 10 МБ × 3 файла на сервис.

HSTS отдаётся с `includeSubDomains`: все поддомены домена должны работать по HTTPS.
Запросы с чужим `Host` или по голому IP nginx отбрасывает (`default_server`).
