"""A station key for a Python reader: the env first, else the shell's own answer.

station_value(key) asks scripts/lib/load-dotenv.sh (load_dotenv --no-env) through bash, so a conf
line, a profile and HIMMEL_CONFIG_DIR resolve exactly as they do for a shell reader. The caller
passes a non-project, config-class key; the shell decides the class.
"""
import os
import subprocess
import sys

_LOADER = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'load-dotenv.sh')
_SCRIPT = '. "$1" && load_dotenv --no-env "$2" && printf %s "${!2:-}"'
_cache = {}


def _cache_key(key):
    config_dir = os.environ.get('HIMMEL_CONFIG_DIR', '')
    cwd = os.getcwd() if config_dir and not os.path.isabs(config_dir) else ''
    return (key, config_dir, cwd, os.environ.get('HIMMEL_PROFILE', ''), os.environ.get('HOME', ''))


def _fail(key, reason):
    sys.stderr.write('station_conf: could not read %s from himmel.conf (%s)\n' % (key, reason))
    return ''


def station_value(key, timeout=10):
    value = os.environ.get(key)
    if value:
        return value
    ck = _cache_key(key)
    if ck in _cache:
        return _cache[ck]
    env = {k: v for k, v in os.environ.items() if k != 'BASH_ENV'}
    env['LC_ALL'] = 'C'
    try:
        res = subprocess.run(
            ['bash', '--noprofile', '--norc', '-c', _SCRIPT, '_', _LOADER, key],
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            env=env, timeout=timeout)
    except subprocess.TimeoutExpired:
        return _fail(key, 'timed out after %ss' % timeout)
    except OSError as e:
        return _fail(key, type(e).__name__)
    if res.returncode != 0:
        return _fail(key, 'exit %d' % res.returncode)
    _cache[ck] = res.stdout.decode('utf-8', 'surrogateescape')
    return _cache[ck]
