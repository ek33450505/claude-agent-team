#!/usr/bin/env python3
"""Tests for the 'distillate' FILE_SOURCE added to cast-ask-index.py (B2 U1).

Covers:
  (1) Indexing a temp CAST_RESUME_PROMPTS_DIR with a 2026-07-06-foo-auto.md file
      inserts a record_fts row with kind='distillate' whose body is searchable via MATCH.
  (2) Re-indexing after the file's content changes UPDATES the row (no duplicate) —
      proves stable ref_id (<path>#0) + delete-then-insert upsert logic.
  (3) Non-recursive: a .md inside a nested subdir of the temp dir is NOT indexed
      (glob_pattern='*.md' is flat).

Uses an isolated CAST_DB_PATH temp DB — never touches the real ~/.claude/cast.db.
Loads cast-ask-index.py via importlib (hyphenated module name).
"""
import importlib.util
import os
import shutil
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

_SCRIPTS_DIR = Path(__file__).parent.parent / 'scripts'
_INDEX_PATH = _SCRIPTS_DIR / 'cast-ask-index.py'

# ── FTS5 availability probe (skip gracefully if the build lacks it) ──────────
_fts5_ok: bool = False
try:
    _conn = sqlite3.connect(':memory:')
    _conn.execute('CREATE VIRTUAL TABLE t USING fts5(x)')
    _conn.close()
    _fts5_ok = True
except Exception:
    _fts5_ok = False

_RECORD_FTS_DDL = """
CREATE VIRTUAL TABLE IF NOT EXISTS record_fts USING fts5(
  kind,
  ref_id  UNINDEXED,
  ts      UNINDEXED,
  title,
  body,
  agent   UNINDEXED,
  project UNINDEXED,
  mtype   UNINDEXED
)
"""


def _init_test_db(db_path: str) -> None:
    """Create the minimal schema needed by cast-ask-index.py in a temp DB."""
    conn = sqlite3.connect(db_path)
    # record_fts is the only table that cast-ask-index.py writes to for file sources.
    conn.execute(_RECORD_FTS_DDL)
    conn.commit()
    conn.close()


def _load_index_module(db_path: str, resume_dir: str):
    """Load cast-ask-index.py with isolated env vars, return the module."""
    os.environ['CAST_DB_PATH'] = db_path
    os.environ['CAST_RESUME_PROMPTS_DIR'] = resume_dir
    # Ensure scripts/ is in sys.path so cast_db import succeeds inside the module.
    scripts_dir = str(_SCRIPTS_DIR)
    if scripts_dir not in sys.path:
        sys.path.insert(0, scripts_dir)
    spec = importlib.util.spec_from_file_location('cast_ask_index', str(_INDEX_PATH))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _count_distillate_rows(db_path: str) -> int:
    conn = sqlite3.connect(db_path)
    row = conn.execute("SELECT COUNT(*) FROM record_fts WHERE kind='distillate'").fetchone()
    conn.close()
    return row[0] if row else 0


def _query_distillate_body_match(db_path: str, term: str) -> list:
    conn = sqlite3.connect(db_path)
    rows = conn.execute(
        "SELECT body FROM record_fts WHERE kind='distillate' AND record_fts MATCH ?",
        (term,),
    ).fetchall()
    conn.close()
    return rows


@unittest.skipUnless(_fts5_ok, 'FTS5 not available in this sqlite3 build')
class TestDistillateFileSource(unittest.TestCase):

    def setUp(self):
        # Save pre-existing env so tearDown restores rather than clobbers it
        # for whichever test module runs next alphabetically.
        self._orig_db_path = os.environ.get('CAST_DB_PATH')
        self._orig_resume_dir = os.environ.get('CAST_RESUME_PROMPTS_DIR')

        # Temp HOME (S4-1 D-D): cast_db._log_error is pinned to
        # Path.home()/.claude/logs/db-write-errors.log; CAST_DB_PATH does not redirect
        # it. Path.home() reads $HOME at call time on POSIX.
        self._home = tempfile.mkdtemp(prefix='cast-distillate-home-')
        self.addCleanup(shutil.rmtree, self._home, True)
        patcher = mock.patch.dict(os.environ, {'HOME': self._home})
        patcher.start()
        self.addCleanup(patcher.stop)

        # Isolated temp DB
        self._db_fd, self._db_path = tempfile.mkstemp(suffix='.db')
        os.close(self._db_fd)
        _init_test_db(self._db_path)

        # Isolated temp resume-prompts dir (flat — no subdirs for the main tests)
        self._resume_dir = tempfile.mkdtemp()

        # Load module under isolated env
        self._mod = _load_index_module(self._db_path, self._resume_dir)

        # Pull the distillate source config out of FILE_SOURCES
        self._distillate_src = next(
            s for s in self._mod.FILE_SOURCES if s['kind'] == 'distillate'
        )

    def tearDown(self):
        # Restore in `finally` so a raise from os.unlink (e.g. file already
        # gone) can never skip the env restore and clobber the next module —
        # that would reintroduce the isolation bug through a different door.
        try:
            os.unlink(self._db_path)
            # Clean up resume dir (and any nested dirs from test 3)
            import shutil
            shutil.rmtree(self._resume_dir, ignore_errors=True)
        finally:
            # Restore env: put back the original value rather than unconditionally
            # popping, which would clobber isolation for tests that run after this
            # module alphabetically (see tests/test_zz_db_isolation_guard.py).
            if self._orig_db_path is None:
                os.environ.pop('CAST_DB_PATH', None)
            else:
                os.environ['CAST_DB_PATH'] = self._orig_db_path
            if self._orig_resume_dir is None:
                os.environ.pop('CAST_RESUME_PROMPTS_DIR', None)
            else:
                os.environ['CAST_RESUME_PROMPTS_DIR'] = self._orig_resume_dir

    # ── Test 1: indexing inserts a searchable distillate row ─────────────────

    def test_index_inserts_distillate_row_searchable_via_match(self):
        distillate_file = os.path.join(self._resume_dir, '2026-07-06-foo-auto.md')
        with open(distillate_file, 'w') as f:
            f.write('# Resume\n\nSpecialist in grizzlybear orchestration workflows.\n')

        count = self._mod._index_file_source(self._distillate_src, rebuild=True)

        self.assertGreater(count, 0, 'Expected at least one chunk row inserted')
        self.assertGreater(_count_distillate_rows(self._db_path), 0)

        # The body must be searchable via FTS MATCH
        hits = _query_distillate_body_match(self._db_path, 'grizzlybear')
        self.assertTrue(len(hits) > 0, 'Expected FTS MATCH on "grizzlybear" to return rows')
        self.assertIn('grizzlybear', hits[0][0])

    # ── Test 2: re-indexing after content change UPDATES (no duplicate) ──────

    def test_reindex_upserts_no_duplicate(self):
        distillate_file = os.path.join(self._resume_dir, '2026-07-06-bar-auto.md')
        with open(distillate_file, 'w') as f:
            f.write('# Resume v1\n\nExpert in platypus engineering.\n')

        self._mod._index_file_source(self._distillate_src, rebuild=True)

        row_count_after_first = _count_distillate_rows(self._db_path)
        self.assertGreater(row_count_after_first, 0)

        # Overwrite file with new content (simulating session-end regeneration)
        with open(distillate_file, 'w') as f:
            f.write('# Resume v2\n\nExpert in walrusbadger systems.\n')

        # Re-index; ref_id is path-based so the upsert must DELETE old + INSERT new
        self._mod._index_file_source(self._distillate_src, rebuild=True)

        row_count_after_second = _count_distillate_rows(self._db_path)
        # Count must NOT grow (delete-then-insert upsert)
        self.assertEqual(
            row_count_after_second, row_count_after_first,
            'Row count grew after re-index — upsert did not deduplicate',
        )

        # New content must be present; old content must be gone
        hits_new = _query_distillate_body_match(self._db_path, 'walrusbadger')
        self.assertTrue(len(hits_new) > 0, 'New content not found after re-index')

        hits_old = _query_distillate_body_match(self._db_path, 'platypus')
        self.assertEqual(len(hits_old), 0, 'Old content still present after upsert — duplicate detected')

    # ── Test 3: nested subdir files are NOT indexed (flat glob only) ─────────

    def test_nested_subdir_md_not_indexed(self):
        # File directly in resume_dir — SHOULD be indexed
        flat_file = os.path.join(self._resume_dir, '2026-07-06-baz-auto.md')
        with open(flat_file, 'w') as f:
            f.write('Top-level distillate. Keyword: rhinoceros.\n')

        # File inside a nested subdir — must NOT be indexed (glob='*.md', not '**/*.md')
        nested_dir = os.path.join(self._resume_dir, '.claude')
        os.makedirs(nested_dir)
        nested_file = os.path.join(nested_dir, 'should-not-index.md')
        with open(nested_file, 'w') as f:
            f.write('Nested file. Keyword: aardvark.\n')

        self._mod._index_file_source(self._distillate_src, rebuild=True)

        # Flat file is indexed
        hits_flat = _query_distillate_body_match(self._db_path, 'rhinoceros')
        self.assertTrue(len(hits_flat) > 0, 'Top-level distillate file was not indexed')

        # Nested file is NOT indexed
        hits_nested = _query_distillate_body_match(self._db_path, 'aardvark')
        self.assertEqual(
            len(hits_nested), 0,
            'Nested subdir .md was indexed — glob_pattern should be flat (*.md, not **/*.md)',
        )


@unittest.skipUnless(_fts5_ok, 'FTS5 not available in this sqlite3 build')
class TestArchivedDistillates(unittest.TestCase):
    """Handoffs moved to archive/YYYY-MM/ keep their mtime; their old-path rows may be the only copy."""

    OLD = 1_700_000_000  # well before anything the tests treat as "new"
    NEW = 1_800_000_000

    def setUp(self):
        tmp = tempfile.mkdtemp(prefix='cast-distillate-arch-')
        self.addCleanup(shutil.rmtree, tmp, True)
        self._root = os.path.join(os.path.realpath(tmp), 'resume')
        os.makedirs(self._root)
        self._db_path = os.path.join(tmp, 'cast.db')
        _init_test_db(self._db_path)
        patcher = mock.patch.dict(os.environ, {'HOME': tmp})  # restores CAST_* too
        patcher.start()
        self.addCleanup(patcher.stop)
        self._mod = _load_index_module(self._db_path, self._root)
        self._src = next(s for s in self._mod.FILE_SOURCES if s['kind'] == 'distillate')
        # A newer flat file sets the high-water mark above every OLD file.
        self._write('new.md', 'newest handoff\n', self.NEW)

    def _write(self, rel, text, mtime=OLD):
        path = os.path.join(self._root, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, 'w') as f:
            f.write(text)
        os.utime(path, (mtime, mtime))
        return path

    def _move(self, old, rel):
        new = os.path.join(self._root, rel)
        os.makedirs(os.path.dirname(new), exist_ok=True)
        os.rename(old, new)
        return new

    def _run(self):
        return self._mod._index_file_source(self._src, rebuild=False)

    def _sql(self, sql, params=()):
        conn = sqlite3.connect(self._db_path)
        try:
            rows = conn.execute(sql, params).fetchall()
            conn.commit()
            return rows
        finally:
            conn.close()

    def _paths(self, kind='distillate'):
        refs = self._sql('SELECT ref_id FROM record_fts WHERE kind = ?', (kind,))
        return sorted(r[0].rsplit('#', 1)[0] for r in refs)

    def _hits(self, term):
        return len(_query_distillate_body_match(self._db_path, term))

    def _assert_map_in_step(self):
        self.assertEqual(
            self._sql('SELECT rowid, kind, ref_id FROM record_fts ORDER BY rowid'),
            self._sql('SELECT fts_rowid, kind, ref_id FROM record_fts_ref ORDER BY fts_rowid'))

    def test_archived_file_older_than_high_water_is_indexed_once(self):
        self._run()
        archived = self._write('archive/2026-07/old.md', 'quokka notes\n')
        self.assertEqual(self._run(), 2)  # the archived file plus the tie at high water
        self.assertIn(archived, self._paths())
        rows = self._sql('SELECT ref_id FROM record_fts ORDER BY ref_id')
        self._run()
        self.assertEqual(self._sql('SELECT ref_id FROM record_fts ORDER BY ref_id'), rows)
        self._assert_map_in_step()

    def test_only_the_archive_month_level_is_added(self):
        self._write('archive/loose.md', 'loosefile\n')
        self._write('archive/2026-07/deep/x.md', 'deepfile\n')
        self._write('some-artifacts/a.md', 'artifactfile\n')
        self._run()
        self.assertEqual(self._paths(), [os.path.join(self._root, 'new.md')])

    def test_other_sources_do_not_backfill_below_high_water(self):
        others = [s for s in self._mod.FILE_SOURCES if s['kind'] != 'distillate']
        for src in others:
            self.assertNotIn('track_moves', src)
            self.assertNotIn('extra_glob_patterns', src)

    def test_moved_file_old_rows_replaced(self):
        old = self._write('a.md', 'wombat handoff\n')
        self._run()
        new = self._move(old, 'archive/2026-07/a.md')
        self._run()
        self.assertNotIn(old, self._paths())
        self.assertIn(new, self._paths())
        self.assertEqual(self._hits('wombat'), 1)
        self._assert_map_in_step()

    def test_moved_and_renamed_file(self):
        old = self._write('a.md', 'numbat handoff\n')
        self._run()
        new = self._move(old, 'archive/2026-08/superseded-a.md')
        self._run()
        self.assertEqual(self._paths(), sorted([new, os.path.join(self._root, 'new.md')]))
        self.assertEqual(self._hits('numbat'), 1)

    def test_missing_file_differing_by_one_character_keeps_rows(self):
        old = self._write('a.md', 'bilby handoff A\n')
        self._run()
        os.unlink(old)
        self._write('archive/2026-07/a.md', 'bilby handoff B\n')
        self._run()
        self.assertIn(old, self._paths())
        self.assertEqual(self._hits('bilby'), 2)

    def test_missing_file_with_no_copy_keeps_rows(self):
        old = self._write('a.md', 'dugong handoff\n')
        self._run()
        os.unlink(old)
        self._run()
        self.assertIn(old, self._paths())

    def test_missing_root_keeps_rows(self):
        self._write('a.md', 'tapir handoff\n')
        self._run()
        before = self._paths()
        os.environ.pop('CAST_RESUME_PROMPTS_DIR')  # HOME has no .claude/resume-prompts
        shutil.rmtree(self._root)
        self._run()
        self.assertEqual(self._paths(), before)

    def test_multi_chunk_file_moved(self):
        size = self._mod.MAX_FILE_BODY
        text = ''.join(f'chunk{i:02d} ' + 'x' * (size - 8) for i in range(12))  # >10: numeric order
        old = self._write('big.md', text)
        self._run()
        new = self._move(old, 'archive/2026-07/big.md')
        self._run()
        self.assertNotIn(old, self._paths())
        self.assertEqual(self._paths().count(new), 12)
        self.assertEqual(self._hits('chunk11'), 1)
        self._assert_map_in_step()

    def test_name_containing_hash(self):
        old = self._write('fix#12.md', 'echidna handoff\n')
        lookalike = self._write('fix#12.md#notes.md', 'platypus handoff\n')
        self._run()
        new = self._move(old, 'archive/2026-07/fix#12.md')
        self._run()
        self.assertNotIn(old, self._paths())
        self.assertIn(new, self._paths())
        self.assertIn(lookalike, self._paths())
        self.assertEqual(self._hits('echidna'), 1)
        self.assertEqual(self._hits('platypus'), 1)
        rows = self._sql('SELECT count(*) FROM record_fts')
        self._run()
        self.assertEqual(self._sql('SELECT count(*) FROM record_fts'), rows)

    def test_read_failure_of_matching_file_keeps_old_rows(self):
        old = self._write('a.md', 'quoll handoff\n')
        self._run()
        new = self._move(old, 'archive/2026-07/a.md')
        self._run_without_reconcile()
        real = self._src['parse']

        def parse(path):
            if path == new:
                raise OSError('boom')
            return real(path)

        with mock.patch.dict(self._src, {'parse': parse}):
            self._run()
        self.assertIn(old, self._paths())
        self._run()
        self.assertNotIn(old, self._paths())

    def _run_without_reconcile(self):
        with mock.patch.object(self._mod, '_drop_moved_paths', lambda *a: None):
            self._run()

    def test_stale_rows_of_the_target_keep_old_rows(self):
        old = self._write('a.md', 'kakapo handoff\n')
        self._run()
        new = self._move(old, 'archive/2026-07/a.md')
        self._run_without_reconcile()
        self._sql('UPDATE record_fts SET body = ? WHERE ref_id = ?', ('stale', new + '#0'))
        self._run()
        self.assertIn(old, self._paths())

    def test_reindex_keeps_rows_of_a_file_named_after_this_path(self):
        first = self._write('fix.md', 'kiwi handoff\n')
        other = self._write('fix.md#notes.md', 'moa handoff\n')
        self._run()
        os.unlink(other)  # its rows are now the only copy
        self._write('fix.md', 'kiwi handoff, edited\n', self.NEW + 1)
        self._run()
        self.assertIn(other, self._paths())
        self.assertEqual(self._hits('moa'), 1)
        self.assertEqual(self._paths().count(first), 1)
        self.assertEqual(self._hits('edited'), 1)
        self._assert_map_in_step()

    def test_shrunk_multi_chunk_file_leaves_no_orphan_chunks(self):
        size = self._mod.MAX_FILE_BODY
        path = self._write('big.md', 'y' * (size * 11 + 5), self.NEW)
        self._run()
        self.assertEqual(self._paths().count(path), 12)
        self._write('big.md', 'shrunk tuatara\n', self.NEW + 1)
        self._run()
        self.assertEqual(self._sql('SELECT ref_id FROM record_fts WHERE ref_id LIKE ?', ('%big.md#%',)),
                         [(path + '#0',)])
        self._assert_map_in_step()

    def test_record_embed_and_other_kinds(self):
        self._sql('CREATE TABLE record_embed (kind TEXT, ref_id TEXT, vec BLOB, ts TEXT, '
                  'PRIMARY KEY (kind, ref_id))')
        old = self._write('a.md', 'takahe handoff\n')
        self._run()
        stay = os.path.join(self._root, 'new.md') + '#0'
        for kind, ref in (('distillate', old + '#0'), ('distillate', stay), ('journal', old + '#0')):
            self._sql('INSERT INTO record_embed VALUES (?, ?, x\'00\', ?)', (kind, ref, 't'))
        conn = sqlite3.connect(self._db_path)
        with conn:
            self._mod._insert_row(conn, 'journal', old + '#0', 't', 't', 'takahe handoff\n')
        conn.close()
        self._move(old, 'archive/2026-07/a.md')
        self._run()
        self.assertEqual(self._sql('SELECT kind, ref_id FROM record_embed ORDER BY kind, ref_id'),
                         [('distillate', stay), ('journal', old + '#0')])
        self.assertEqual(self._paths('journal'), [old])
        self._assert_map_in_step()


if __name__ == '__main__':
    unittest.main()
