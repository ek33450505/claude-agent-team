#!/usr/bin/env python3
"""Tests for _log_injection() in cast-memory-router.py (writer of injection_log)."""
import os
import shutil
import sys
import sqlite3
import tempfile
import unittest
from pathlib import Path
from unittest import mock

_SCRIPTS_DIR = str(Path(__file__).parent.parent / 'scripts')
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)


def setUpModule():
    # Temp HOME (S4-1 D-D): cast_db._log_error is pinned to
    # Path.home()/.claude/logs/db-write-errors.log and CAST_DB_PATH does not redirect
    # it, so expected-error paths would otherwise write to the real log.
    home = tempfile.mkdtemp(prefix='cast-router-home-')
    unittest.addModuleCleanup(shutil.rmtree, home, True)
    patcher = mock.patch.dict(os.environ, {'HOME': home})
    patcher.start()
    unittest.addModuleCleanup(patcher.stop)


def _import_router():
    """Import the memory router module under an isolated CAST_DB_PATH."""
    # cast-memory-router.py has a hyphen so we can't use normal import
    import importlib.util
    spec = importlib.util.spec_from_file_location(
        'cast_memory_router',
        str(Path(_SCRIPTS_DIR) / 'cast-memory-router.py')
    )
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _create_test_db(path: str) -> sqlite3.Connection:
    """Seed a minimal test DB with agent_memories and injection_log tables."""
    conn = sqlite3.connect(path)
    conn.execute('PRAGMA journal_mode=WAL')

    # agent_memories table (minimal columns needed)
    conn.execute("""
        CREATE TABLE IF NOT EXISTS agent_memories (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            agent TEXT,
            type TEXT,
            name TEXT,
            description TEXT,
            content TEXT,
            importance REAL DEFAULT 0.5,
            confidence REAL DEFAULT 1.0,
            last_validated_at TEXT,
            decay_rate REAL DEFAULT 0.1,
            retrieval_count INTEGER DEFAULT 0,
            valid_to TEXT,
            updated_at TEXT
        )
    """)

    # injection_log table
    conn.execute("""
        CREATE TABLE IF NOT EXISTS injection_log (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            session_id TEXT,
            prompt_hash TEXT,
            fact_id INTEGER NOT NULL,
            score REAL,
            score_breakdown TEXT,
            injected_at TEXT
        )
    """)

    conn.commit()
    return conn


class TestLogInjection(unittest.TestCase):
    """Tests for _log_injection() using an isolated temp DB."""

    def setUp(self):
        # Create isolated temp DB
        self._orig_db_path = os.environ.get('CAST_DB_PATH')
        self._tmp = tempfile.NamedTemporaryFile(suffix='.db', delete=False)
        self._tmp.close()
        os.environ['CAST_DB_PATH'] = self._tmp.name
        # Seed
        conn = _create_test_db(self._tmp.name)
        conn.close()
        # Import router with the correct DB env
        self.router = _import_router()

    def tearDown(self):
        # Restore in `finally` so a raise from os.unlink (e.g. file already
        # gone) can never skip the env restore and clobber the next module —
        # that would reintroduce the isolation bug through a different door.
        try:
            os.unlink(self._tmp.name)
        finally:
            if self._orig_db_path is None:
                os.environ.pop('CAST_DB_PATH', None)
            else:
                os.environ['CAST_DB_PATH'] = self._orig_db_path

    def test_injection_log_written_for_memory_hit(self):
        """An integer fact_id produces an injection_log row."""
        conn = sqlite3.connect(self._tmp.name)
        before = conn.execute('SELECT COUNT(*) FROM injection_log').fetchone()[0]

        self.router._log_injection(
            session_id='test-session-123',
            prompt='resume distillate bullet points',
            fact_id=7,
            score=0.6,
            score_breakdown_dict={'fts_rank': 0.6, 'kind': 'memory'},
        )

        after = conn.execute('SELECT COUNT(*) FROM injection_log').fetchone()[0]
        conn.close()
        self.assertEqual(after, before + 1,
                         'injection_log must gain one row for an integer fact_id')

    def test_injection_log_NOT_written_for_distillate_hit(self):
        """fact_id=None must produce NO injection_log row."""
        conn = sqlite3.connect(self._tmp.name)
        before = conn.execute('SELECT COUNT(*) FROM injection_log').fetchone()[0]

        # _log_injection skips when fact_id is None
        self.router._log_injection(
            session_id='test-session-123',
            prompt='session distillate',
            fact_id=None,
            score=0.5,
            score_breakdown_dict={'fts_rank': 0.5, 'kind': 'distillate'},
        )

        after = conn.execute('SELECT COUNT(*) FROM injection_log').fetchone()[0]
        conn.close()
        self.assertEqual(after, before, 'No injection_log row must be written for distillate (id=None)')


if __name__ == '__main__':
    unittest.main()
