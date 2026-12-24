"""CAST reads Claude Code's real session variable, CLAUDE_CODE_SESSION_ID.

Covers the readers that had no test of the env fallback: cast_ack, the egress sentinel,
orchestrate-dispatch, cast-post-tool's dispatch log and the git guard's audit labels.
Every test sets or clears both env names itself, so results do not depend on whether the
suite runs inside a Claude session. Nothing here touches the real HOME or cast.db.
"""

import importlib.util
import io
import json
import os
import shutil
import sys
import tempfile
import unittest
from unittest import mock

SCRIPTS = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'scripts')
_KEYS = ('CLAUDE_CODE_SESSION_ID', 'CAST_SESSION_ID', 'CLAUDE_SESSION_ID')


def _load(name, filename):
    if SCRIPTS not in sys.path:
        sys.path.insert(0, SCRIPTS)
    spec = importlib.util.spec_from_file_location(name, os.path.join(SCRIPTS, filename))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class _SessionEnv(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        patcher = mock.patch.dict(os.environ, {'HOME': self.tmp,
                                               'CAST_DB_PATH': os.path.join(self.tmp, 'cast.db')})
        patcher.start()
        self.addCleanup(patcher.stop)
        for key in _KEYS:
            os.environ.pop(key, None)
        # The old name is never set by Claude Code: a reader must ignore it.
        os.environ['CLAUDE_SESSION_ID'] = 'old-name'


class TestCastAck(_SessionEnv):
    def _recorded_session(self):
        ack = _load('cast_ack_sid', 'cast_ack.py')
        rows = []
        with mock.patch.object(ack, 'db_write', lambda table, payload: rows.append(payload) or True), \
                mock.patch.object(ack, '_git', return_value=None):
            ack.record_ack('CAST_POLICY_OVERRIDE', '1', 'test')
        return rows[0]['session_id']

    def test_uses_claude_code_session_id(self):
        os.environ['CLAUDE_CODE_SESSION_ID'] = 'code-sess'
        self.assertEqual(self._recorded_session(), 'code-sess')

    def test_ignores_old_name(self):
        self.assertIsNone(self._recorded_session())


class TestEgressSentinel(_SessionEnv):
    def _session_for(self, payload):
        mod = _load('egress_sid', 'cast-egress-sentinel.py')
        os.environ.pop('CLAUDE_SUBPROCESS', None)
        seen = []
        with mock.patch.object(mod, 'evaluate', lambda t, i, s: seen.append(s)), \
                mock.patch.object(sys, 'stdin', io.StringIO(json.dumps(payload))), \
                mock.patch.dict(os.environ, {'CLAUDE_SUBPROCESS': '0'}):
            mod.main()
        return seen[0]

    def test_env_fallback(self):
        os.environ['CLAUDE_CODE_SESSION_ID'] = 'code-sess'
        self.assertEqual(self._session_for({'tool_name': 'Bash'}), 'code-sess')

    def test_payload_wins(self):
        os.environ['CLAUDE_CODE_SESSION_ID'] = 'code-sess'
        self.assertEqual(self._session_for({'session_id': 'pay'}), 'pay')

    def test_ignores_old_name(self):
        self.assertEqual(self._session_for({'tool_name': 'Bash'}), 'unknown')


class TestOrchestrateDispatch(_SessionEnv):
    def setUp(self):
        super().setUp()
        self.mod = _load('orch_sid', 'orchestrate-dispatch.py')

    def test_uses_claude_code_session_id(self):
        os.environ['CLAUDE_CODE_SESSION_ID'] = 'code-sess'
        self.assertEqual(self.mod._session_id(), 'code-sess')

    def test_cast_session_id_still_wins(self):
        os.environ.update(CLAUDE_CODE_SESSION_ID='code-sess', CAST_SESSION_ID='cast-sess')
        self.assertEqual(self.mod._session_id(), 'cast-sess')

    def test_ignores_old_name(self):
        self.assertEqual(self.mod._session_id(), 'unknown')

    def test_quality_gate_row_uses_claude_code_session_id(self):
        os.environ['CLAUDE_CODE_SESSION_ID'] = 'code-sess'
        rows = []
        fake_db = mock.Mock()
        fake_db.db_write = lambda table, payload: rows.append(payload) or True
        with mock.patch.dict(sys.modules, {'cast_db': fake_db}), \
                mock.patch.object(self.mod, '_setup_cast_db'):
            with self.assertRaises(SystemExit):
                self.mod.cmd_log_quality_gate('b1', 'a', 'DONE', 'true', '0')
        self.assertEqual(rows[0]['session_id'], 'code-sess')


class TestPostToolDispatchLog(_SessionEnv):
    def _logged_session(self, extra):
        mod = _load('post_tool_sid', 'cast-post-tool.py')
        entries = []
        data = {'tool_input': {'subagent_type': 'commit', 'prompt': 'x'}}
        data.update(extra)
        with mock.patch.object(mod, '_append_routing_log', entries.append):
            mod.part3_agent_logging(data)
        return entries[0]['session_id']

    def test_payload_wins(self):
        os.environ['CLAUDE_CODE_SESSION_ID'] = 'code-sess'
        self.assertEqual(self._logged_session({'session_id': 'pay'}), 'pay')

    def test_non_str_payload_falls_back_to_env(self):
        os.environ['CLAUDE_CODE_SESSION_ID'] = 'code-sess'
        for bad in ('', 5, ['x'], None):
            self.assertEqual(self._logged_session({'session_id': bad}), 'code-sess', repr(bad))

    def test_unknown_when_neither(self):
        self.assertEqual(self._logged_session({}), 'unknown')


class TestGitGuardAuditLabel(_SessionEnv):
    def setUp(self):
        super().setUp()
        self.guard = _load('git_guard_sid', 'cast-git-guard.py')

    def test_override_label(self):
        os.environ['CLAUDE_CODE_SESSION_ID'] = 'code-sess'
        self.assertEqual(self.guard._override_session_id(None), 'code-sess')
        self.assertEqual(self.guard._override_session_id('pay'), 'pay')

    def test_override_label_ignores_old_name(self):
        self.assertEqual(self.guard._override_session_id(None), 'default')

    def test_hatch_session_id(self):
        os.environ['CLAUDE_CODE_SESSION_ID'] = 'code-sess'
        self.assertEqual(self.guard._hatch_session_id_uncached('/nowhere'), 'code-sess')

    def test_policy_override_audit_label(self):
        os.environ.update(CLAUDE_CODE_SESSION_ID='code-sess', CAST_POLICY_OVERRIDE='1')
        seen = []
        with mock.patch.object(self.guard, '_read_policy_config', return_value=('missing', None)), \
                mock.patch.object(self.guard, '_running_from_installed_scripts', return_value=True), \
                mock.patch.object(self.guard, '_audit_policy_override',
                                  lambda *a: seen.append(a[-1])):
            self.guard._policy_evaluate('/tmp/x.py', None)
        self.assertEqual(seen, ['code-sess'])


if __name__ == '__main__':
    unittest.main()
