#!/bin/sh
# Ждёт PostgreSQL -> применяет миграции -> запускает команду контейнера (по умолчанию uvicorn из CMD).
set -e

python - <<'PY'
import sys
import time

import psycopg
from sqlalchemy.engine import make_url

from mysite.config import DATABASE_URL

url = make_url(DATABASE_URL)
for attempt in range(1, 31):
    try:
        psycopg.connect(
            host=url.host,
            port=url.port or 5432,
            user=url.username,
            password=url.password,
            dbname=url.database,
            connect_timeout=3,
        ).close()
        break
    except psycopg.OperationalError:
        print(f'База данных недоступна, попытка {attempt}/30', flush=True)
        time.sleep(2)
else:
    sys.exit('База данных так и не стала доступна')
PY

alembic upgrade head

exec "$@"
