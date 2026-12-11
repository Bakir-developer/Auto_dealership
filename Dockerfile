FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

WORKDIR /app

# uid 1000 совпадает с пользователем ubuntu на EC2 — bind-mount ./media доступен на запись без chown
RUN groupadd --gid 1000 app && useradd --uid 1000 --gid app --no-create-home --shell /usr/sbin/nologin app

COPY requirements.txt /app/
RUN pip install -r requirements.txt

# код принадлежит root: процесс приложения не может его перезаписать; писать можно только в media
COPY . /app/
RUN mkdir -p /app/media/car_images /app/media/trade_in_images \
    && chown -R app:app /app/media

USER app

EXPOSE 8000

HEALTHCHECK --interval=30s --timeout=5s --start-period=40s --retries=3 \
    CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=4)" || exit 1

ENTRYPOINT ["sh", "/app/docker/entrypoint.sh"]
# Один процесс uvicorn, без --workers: в lifespan крутится reservation_scheduler,
# при нескольких воркерах истечение брони запускалось бы параллельно в каждом.
# Доверенные прокси для X-Forwarded-* — переменная FORWARDED_ALLOW_IPS (адрес nginx, см. docker-compose.yml).
CMD ["uvicorn", "main:auto_app", "--host", "0.0.0.0", "--port", "8000", "--proxy-headers"]
