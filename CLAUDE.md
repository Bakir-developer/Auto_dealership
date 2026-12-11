# CLAUDE.md — FastAPI Auto Salon

Бэкенд (REST API) одного автосалона в Кыргызстане: новые и б/у авто, CRM (заявки),
сделки с бронью и скидками, trade-in, отзывы. Онлайн-оплаты нет.
Отвечай пользователю на русском.

## Стек
FastAPI · синхронный SQLAlchemy 2.0 · PostgreSQL 16 (драйвер psycopg 3) · Alembic · Pydantic v2 ·
passlib/bcrypt · python-jose (JWT access + refresh) · sqladmin · Docker + docker-compose + nginx +
Let's Encrypt ·
pytest · black / isort / flake8.

## Главные документы
- **Стиль и структура — СТРОГО по `docs/STYLE_GUIDE.md`.** Не изобретай свою архитектуру,
  не добавляй слои `services/` / `repositories/`, не разбивай `models.py` и `schema.py` на файлы,
  не переходи на async SQLAlchemy.
- ТЗ — `docs/PROJECT_SPEC.md` (роли, модели, бизнес-правила).
- Этапы — `docs/ROADMAP.md`. Планы этапов — `docs/plans/`.

## ПРАВИЛО ЭТАПОВ (обязательно)
1. Работаем строго по **одному** этапу из `docs/ROADMAP.md`.
2. Делай **только** то, что входит в текущий этап. Не создавай файлы будущих этапов «заранее»
   (никаких пустых роутеров, заглушек, TODO-модулей).
3. Если для текущего этапа нужно что-то из будущего — остановись и спроси.
4. После этапа — отчёт и **ОСТАНОВКА** до подтверждения автора. Следующий этап сам не начинай.

## Структура (кратко, подробно — в STYLE_GUIDE)
```
main.py  alembic.ini  alembic/  Dockerfile  docker/entrypoint.sh  nginx/templates/  scripts/
docker-compose.yml (прод)  docker-compose.override.yml (dev)  docker-compose.test.yml (pytest)
requirements.txt (прод)  requirements-dev.txt (+ pytest, black, isort, flake8)
mysite/config.py
mysite/db/{database.py, models.py, schema.py}
mysite/api/{auth.py, dependencies.py, <entity>.py}
mysite/admin/{setup.py, view.py}
tests/
```
Ключевое: `get_db` — один раз в `mysite/db/database.py`; приложение — `auto_app`;
роутеры — `<entity>_router` с путями `/create`, `/list`, `/detail`, `/update/{id}`, `/delete/{id}`;
`model_dump()` вместо `.dict()`; ошибки — `HTTPException` с текстом на русском.

**Структура проекта зафиксирована — не создавать, не переименовывать и не перемещать файлы
в `mysite/` без разрешения автора.** Новые файлы `mysite/api/<entity>.py` — только те, что прямо
перечислены в текущем этапе `docs/ROADMAP.md`. Если кажется, что структуру нужно изменить, — спроси.

## База данных
- **PostgreSQL 16**, драйвер psycopg 3: `DATABASE_URL=postgresql+psycopg://user:pass@host:5432/db`.
  Дефолт в `mysite/config.py` — `postgresql+psycopg://postgres:postgres@localhost:5432/auto_salon`.
- В Docker `DATABASE_URL` собирается в `docker-compose.yml` из `POSTGRES_*` (хост `db`), данные —
  в named volume `pgdata`. Порт БД наружу не публикуется (в dev-override — только на 127.0.0.1).
- `mysite/db/database.py`: `pool_pre_ping=True`, `pool_size=5`, `max_overflow=10`,
  `connect_args={'options': '-c timezone=UTC'}` — timestamptz всегда возвращается в UTC.
- Миграции — только в `alembic/` (на неё указывает `alembic.ini`), `compare_type=True`.
  В контейнере `fast_web` миграции применяет `docker/entrypoint.sh` при старте (`alembic upgrade head`).
- **Сброс БД для разработки** (делает автор): `alembic downgrade base` → `alembic upgrade head` →
  `python -m mysite.seed`. Удалять тома docker агентам запрещено.
- **Тесты** — отдельный PostgreSQL из `docker-compose.test.yml` (порт 5433, tmpfs, данные не сохраняются):
  `docker compose -f docker-compose.test.yml up -d --wait`, затем `pytest -q`.
  `TEST_DATABASE_URL` (по умолчанию `postgresql+psycopg://postgres:postgres@localhost:5433/auto_salon_test`,
  в имени обязательно `test`). Изоляция: внешняя транзакция + SAVEPOINT
  (`join_transaction_mode='create_savepoint'`), после теста всё откатывается.

### Особенности PostgreSQL (учитывать в коде)
- **Бронь** — атомарный условный `UPDATE car SET status='reserved' WHERE id=:id AND status='available'`;
  `rowcount == 0` → 409 «Авто уже забронировано». Так же — назначение заявок и trade-in продавцу.
- **Деньги:** `Numeric(14, 2)`, проценты — `Numeric(5, 2)`; все расчёты только через `Decimal` (никаких `float`).
- **Время:** `DateTime(timezone=True)` (timestamptz), хранится в UTC; текущее время —
  `datetime.now(timezone.utc)`. Из БД приходит aware datetime в UTC. Naive datetime от клиента — 422.
- **Enum:** `sa.Enum` в PostgreSQL — отдельный тип (`CREATE TYPE`). Новое значение Enum требует миграции
  (`ALTER TYPE ... ADD VALUE`); `downgrade` таблиц должен удалять и типы (`sa.Enum(name=...).drop(bind)`).
- **Boolean** `server_default` — `sa.true()` / `sa.false()`, не `sa.text('1')`.
- **JSON** (не `JSONB`) — как в STYLE_GUIDE.
- **Регистронезависимое сравнение** названий марок и моделей — `casefold()` в Python (решение автора).
- uvicorn — **один процесс, без `--workers`**: в lifespan крутится `reservation_scheduler`.

## Рассрочка
- Условия рассрочки задаются для каждой машины отдельно: `installment_available`,
  `min_down_payment_percent`, `max_term_months`, `installment_rate_percent` (модель `Car`).
- Пустое поле у машины → значение по умолчанию из `SalonSettings`.
- Условия машины меняют только seller и admin (client — только просмотр, иначе 403);
  значения по умолчанию в `SalonSettings` меняет только admin. Каждое изменение → `AuditLog`.
- Калькулятор всегда берёт условия конкретной машины: взнос ниже минимума и срок вне диапазона → 422,
  рассрочка выключена → 400.
- Деньги — только `Decimal`; переплата не может быть отрицательной.
- Любая новая функция, связанная с ценой, сделками или оплатой, обязана учитывать эти условия.

## Окружение
- **Windows 11 + PyCharm.** Виртуальное окружение: `.venv` (`.venv\Scripts\python.exe`).
- Shell-инструменты: Bash (Git Bash) и PowerShell. Пути в командах — через `/` или в кавычках.
- В PowerShell 5.1 нет `&&` — используй `;` или `if ($?) { ... }`.
- Предпочитай `python -m <tool>` (работает без активации venv):
  `.venv/Scripts/python.exe -m pytest -q`.

## Команды
| Задача | Команда |
|---|---|
| Запуск (dev: db + fast_web с --reload, порт 8000) | `docker compose up --build` |
| Запуск (прод на сервере) | `COMPOSE_FILE=docker-compose.yml` в `.env`, затем `docker compose up -d --build` |
| Деплой | см. `docs/DEPLOY.md` |
| Логи | `docker compose logs -f fast_web` |
| Новая миграция | `alembic revision --autogenerate -m "описание"` |
| Применить | `alembic upgrade head` |
| Откатить одну | `alembic downgrade -1` |
| Миграции в docker | `docker compose exec fast_web alembic upgrade head` |
| Первый админ | `python -m mysite.seed` (в docker: `docker compose run --rm seed`) |
| Бэкап БД | `bash scripts/backup_db.sh` (в `./backups`, хранятся 14 дней) |
| БД для тестов | `docker compose -f docker-compose.test.yml up -d --wait` |
| Тесты | `pytest -q` |
| Зависимости (dev) | `pip install -r requirements-dev.txt` |
| Форматирование | `black . && isort .` (PowerShell: `black .; isort .`) |
| Линтер | `flake8` |
| Локальный сервер | `uvicorn main:auto_app --reload` |

## Агенты (`.claude/agents/`)
explorer (поиск), architect (план этапа → `docs/plans/`), coder (код), db-specialist (модели и
миграции), tester (pytest), reviewer (ревью diff), security-auditor (безопасность),
debugger (баги). Каждый агент первым делом читает этот файл и `docs/STYLE_GUIDE.md`.

## Команды Claude (`.claude/commands/`)
- `/stage <N>` — выполнить этап N: architect → coder/db-specialist → tester →
  reviewer + security-auditor → исправления → отчёт → СТОП.
- `/crud <сущность>` — CRUD-роутер по skill `crud-router`.
- `/review` — reviewer + security-auditor по текущему `git diff`.
- `/fix <описание>` — debugger → tester → reviewer.
- `/plan <описание>` — только architect.

## Skills (`.claude/skills/`)
`my-style`, `crud-router`, `alembic-migration`, `testing`.

## Хуки (`.claude/hooks/`, работают автоматически)
- Блокируются: `rm -rf`, `DROP TABLE/DATABASE/SCHEMA`, `TRUNCATE`, `docker volume rm/prune`,
  `docker compose down -v`, удаление файлов БД (`*.db`, `*.sqlite3`), git-команды,
  меняющие историю/remote, и `gh`.
- Запрещена запись в `.env` (кроме `.env.example`) и правка **закоммиченных** файлов
  `alembic/versions/` (новую ещё не закоммиченную миграцию править можно).
- После правки `.py` — автоматически black + isort, затем flake8 (ошибки вернутся агенту — исправь).
- При завершении ответа, если менялись `.py` и есть `tests/` — `pytest -q -x`; падение = доработать.

## Git — СТРОГО
- Агент **НЕ делает коммиты**, не делает push/pull/fetch/merge/rebase/reset/checkout/switch/
  branch/tag/stash, не трогает remote и **не работает с GitHub** (`gh` запрещён).
  GitHub MCP **не подключать**.
- Разрешено только читать: `git status`, `git diff`, `git log`, `git show`.
- В конце этапа выдай: список изменённых/созданных файлов и **предложенное сообщение коммита**
  в формате Conventional Commits, например:
  `feat(db): add models, schemas and initial migration (stage 1)`.
- Коммит и push автор делает **вручную**.

## Безопасность
- Никогда не читай и не выводи содержимое `.env`. Секреты — только через `mysite/config.py`.
- В схемах ответа нет `password`/токенов. Пароли — только bcrypt-хеш.
- Client видит только свои объекты (чужой → 404); seller — только свои заявки/сделки.
- Только ORM / параметризованные запросы, никаких f-строк в SQL.

## Определение «готово» (Definition of Done)
- [ ] Код строго в стиле `docs/STYLE_GUIDE.md`, в рамках текущего этапа.
- [ ] `black --check .`, `isort --check-only .`, `flake8` — чисто.
- [ ] `pytest -q` — зелёный (если тесты есть).
- [ ] Миграции применяются (`upgrade head`) и откатываются (`downgrade -1`).
- [ ] Ревью (reviewer + security-auditor) пройдено, 🔴 critical исправлены.
- [ ] `docs/ROADMAP.md` — чекбоксы этапа отмечены.
- [ ] Отчёт: что сделано, список файлов, предложенный коммит. Затем СТОП.
