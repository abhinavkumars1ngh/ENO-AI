import os
import uuid
from datetime import datetime, timezone

from sqlalchemy import create_engine, inspect, text
from sqlalchemy.orm import sessionmaker

from backend.core.config import DATABASE_URL, PROJECT_ROOT
from backend.models.schema import Base


def check_db_safety_guard(db_url: str) -> None:
    """Fails loudly if tests attempt to connect to the live database."""
    is_testing = os.getenv("ENO_TESTING") in {"1", "true", "True"} or "PYTEST_CURRENT_TEST" in os.environ
    if is_testing:
        clean_url = str(db_url).lower().strip()
        live_db_suffix = "storage/db/eno.db"
        live_abs_path = str(PROJECT_ROOT / "storage" / "db" / "eno.db").lower()
        if live_db_suffix in clean_url or live_abs_path in clean_url:
            raise RuntimeError(
                f"FATAL SECURITY VIOLATION: Test suite is attempting to connect to the live database ({db_url})! "
                "Tests must run on an isolated temp or in-memory database."
            )


check_db_safety_guard(DATABASE_URL)

_is_sqlite = DATABASE_URL.startswith("sqlite")

if _is_sqlite:
    _db_path = DATABASE_URL.split("sqlite:///", 1)[-1]
    if _db_path and _db_path != ":memory:":
        os.makedirs(os.path.dirname(os.path.abspath(_db_path)), exist_ok=True)
    engine = create_engine(DATABASE_URL, connect_args={"check_same_thread": False})
else:
    engine = create_engine(DATABASE_URL, pool_pre_ping=True, pool_recycle=1800)

SessionLocal = sessionmaker(autocommit=False, autoflush=False, bind=engine)


def _migrate_users_table(target_engine=None):
    """
    Ensures existing local eno.db has `public_id` column on `users` and that
    at least one local owner User row exists for zero-config single-user operation.
    """
    eng = target_engine or engine
    insp = inspect(eng)
    if "users" not in insp.get_table_names():
        return
    cols = {c["name"] for c in insp.get_columns("users")}

    with eng.begin() as conn:
        if "public_id" not in cols:
            conn.execute(text("ALTER TABLE users ADD COLUMN public_id VARCHAR"))
        if "preferred_model" not in cols:
            conn.execute(text("ALTER TABLE users ADD COLUMN preferred_model VARCHAR DEFAULT 'standard'"))

        rows = conn.execute(text("SELECT id FROM users WHERE public_id IS NULL")).fetchall()
        for (uid,) in rows:
            conn.execute(
                text("UPDATE users SET public_id = :pid WHERE id = :id"),
                {"pid": uuid.uuid4().hex, "id": uid},
            )
        conn.execute(text("CREATE UNIQUE INDEX IF NOT EXISTS ix_users_public_id ON users (public_id)"))

        # Ensure default local user exists
        user_count = conn.execute(text("SELECT COUNT(id) FROM users")).scalar() or 0
        if user_count == 0:
            conn.execute(
                text(
                    "INSERT INTO users (username, email, role, public_id, created_at) "
                    "VALUES ('local', 'local@eno.ai', 'owner', :pid, :dt)"
                ),
                {"pid": uuid.uuid4().hex, "dt": datetime.now(timezone.utc)},
            )


def _ensure_life_and_companion_tables(target_engine=None):
    """Additive migration: ensures chat_attachments, paired_devices, and life_state exist."""
    eng = target_engine or engine
    insp = inspect(eng)
    tables = set(insp.get_table_names())
    with eng.begin() as conn:
        for tbl_name in ("chat_attachments", "paired_devices", "life_state"):
            if tbl_name not in tables and tbl_name in Base.metadata.tables:
                Base.metadata.tables[tbl_name].create(bind=conn, checkfirst=True)

        # Ensure singleton LifeState row (id=1) exists
        life_count = conn.execute(text("SELECT COUNT(id) FROM life_state")).scalar() or 0
        if life_count == 0:
            now_dt = datetime.now(timezone.utc)
            conn.execute(
                text(
                    "INSERT INTO life_state "
                    "(id, mood, energy, curiosity, social, boredom, activity, current_thought, do_not_disturb, last_interaction_at, total_interactions, updated_at) "
                    "VALUES (1, 'chill', 0.85, 0.35, 0.75, 0.15, 'observing', 'Settling in on the desk...', 0, :dt, 0, :dt)"
                ),
                {"dt": now_dt},
            )


def init_db(engine_to_use=None):
    eng = engine_to_use or engine
    check_db_safety_guard(str(eng.url))
    Base.metadata.create_all(bind=eng)
    _migrate_users_table(target_engine=eng)
    _ensure_life_and_companion_tables(target_engine=eng)


def get_db():
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()
