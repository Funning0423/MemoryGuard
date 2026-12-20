"""Run with python3 -B tests/guard_defaults.py. Uses an empty HOME and mock OS actions."""
from pathlib import Path
from unittest.mock import Mock, patch
import tempfile, os, subprocess, sys, importlib.util, contextlib, io, json, ast
src = Path(__file__).resolve().parents[1] / 'Resources/scripts/mac_cleaner.py'
with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, {'HOME': tmp}), patch.object(subprocess, 'Popen', side_effect=AssertionError('external process forbidden')):
    spec = importlib.util.spec_from_file_location('mock_cleaner', src)
    m = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = m
    spec.loader.exec_module(m)
    assert m.HOME == Path(tmp).resolve()
    for func in ('clean_path_target', 'run_cmd_capture', 'compile_guard_gate_binary', 'try_acquire_lock_fd', 'uninstall_guard_launch_agent', 'install_guard_launch_agent', 'scan_user_caches', 'scan_system_and_media'):
        setattr(m, func, Mock(side_effect=AssertionError(func)))
    m.fast_available_bytes = lambda x: 1
    m.CONFIG_DIR.mkdir(parents=True)
    file = m.GUARD_CONFIG_FILE
    for raw in [None, '', '{', '[]', '{}', '{"language":"en"}', '{"enabled":1}', '{"enabled":"true"}', '{"enabled":false}', '{"enabled":null}', '{"enabled":true,"threshold_gb":"8"}', '{"enabled":true,"threshold_gb":-1}']:
        if raw is not None:
            file.write_text(raw)
        assert m.load_guard_config()['enabled'] is False
        for force in (False, True):
            assert m.execute_auto_guard_check(force=force)['status'] == 'paused'
    print('PASS 12 disabled states, regular and forced checks')
    file.write_text('{"enabled":true,"language":"en","threshold_gb":8,"interval_sec":60}')
    assert m.load_guard_config()['enabled'] is True

    def cmd(*args):
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            return m.main(['--lang', 'en', 'guard', *args])

    def boot(cfg):
        assert m.load_guard_config()['enabled'] is False and m.GUARD_MUTE_FILE.exists()
        return (False, 'mock bootstrap failure')
    m.install_guard_launch_agent = boot
    assert cmd('install') == 1 and m.load_guard_config()['enabled'] is False and m.GUARD_MUTE_FILE.exists()
    m.install_guard_launch_agent = Mock(side_effect=OSError('mock error'))
    assert cmd('install') == 1 and (not m.load_guard_config()['enabled'])
    print('PASS bootstrap failed, exception left guard paused')
    m.install_guard_launch_agent = lambda cfg: (True, 'mock OK')
    orig = m.atomic_write_text

    def fail_final(path, txt, *a, **kw):
        if path == file and json.loads(txt)['enabled']:
            return False
        return orig(path, txt, *a, **kw)
    with patch.object(m, 'atomic_write_text', side_effect=fail_final):
        assert cmd('install') == 1 and (not m.load_guard_config()['enabled'])
    assert cmd('install', '--threshold-gb', '7.5', '--interval-sec', '300', '--no-notify') == 0
    cfg = m.load_guard_config()
    assert cfg['enabled'] and (not cfg['notify']) and (cfg['language'] == 'en') and (cfg['threshold_gb'] == 7.5) and (cfg['interval_sec'] == 300) and (not m.GUARD_MUTE_FILE.exists())
    with patch.object(m, 'atomic_write_text', return_value=False):
        assert cmd('pause') == 1
    assert cmd('pause') == 0 and (not m.load_guard_config()['enabled']) and m.GUARD_MUTE_FILE.exists()
    assert cmd('resume') == 0 and m.load_guard_config()['enabled'] and (not m.GUARD_MUTE_FILE.exists())
    m.uninstall_guard_launch_agent = lambda : (False, 'mock failure')
    assert cmd('uninstall') == 1 and (not m.load_guard_config()['enabled'])
    print('PASS persisted success, final write failure, pause write failure, pause, resume and uninstall failure')
    tree = ast.parse(src.read_text())
    trash = [{k.arg: k.value for k in c.keywords} for c in ast.walk(tree) if isinstance(c, ast.Call) and any((k.arg == 'id' and getattr(k.value, 'value', None) == 'sys_trash' for k in c.keywords))]
    assert len(trash) == 1 and trash[0]['quick_eligible'].value is False
    assert 'allow_trash_root=False' in ast.unparse(next((fn for fn in tree.body if getattr(fn, 'name', '') == 'cmd_quick_clean')))
    print('PASS Trash excluded at source and quick-clean guard')
