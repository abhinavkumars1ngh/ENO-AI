"""Pytest configuration isolating tests to a temporary database and storage dir."""
from __future__ import annotations

import os
import tempfile

_TEST_ROOT = tempfile.mkdtemp(prefix="eno_test_")
os.environ["ENO_TESTING"] = "1"
os.environ.setdefault("STORAGE_DIR", _TEST_ROOT)
os.environ.setdefault("DATABASE_URL", f"sqlite:///{_TEST_ROOT}/test_eno.db")
