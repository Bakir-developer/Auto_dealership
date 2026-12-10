import psycopg2
from sqlalchemy.engine import make_url
from mysite.config import DATABASE_URL

u = make_url(DATABASE_URL)
print("host:", u.host, "port:", u.port, "user:", u.username, "db:", u.database)
try:
    psycopg2.connect(host=u.host, port=u.port, user=u.username,
                     password=u.password, dbname=u.database)
    print("OK, connected")
except UnicodeDecodeError as e:
    print("Real server error:", e.object.decode("cp1251", errors="replace"))