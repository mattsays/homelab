#!/usr/bin/python3
"""Forced SSH command: accept only a validated TLS pair for ddns.puccia.org."""
import fcntl
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

base = Path('/etc/sing-box/tls')
base.mkdir(mode=0o700, exist_ok=True)
lock = open(base / '.lock', 'w')
fcntl.flock(lock, fcntl.LOCK_EX)
data = json.loads(sys.stdin.buffer.read(131073))
if set(data) != {'certificate', 'key'}:
    raise ValueError('Expected certificate and key only')
stage = Path(tempfile.mkdtemp(prefix='cert-', dir=base))
def run(*args):
    return subprocess.check_output(args, stderr=subprocess.PIPE)
try:
    for name, value in [('fullchain.pem', data['certificate']), ('privkey.pem', data['key'])]:
        path = stage / name
        path.write_text(value)
        path.chmod(0o600)
    cert, key = str(stage / 'fullchain.pem'), str(stage / 'privkey.pem')
    hostname_check = run('openssl', 'x509', '-in', cert, '-noout', '-checkhost', 'ddns.puccia.org')
    if b'does match certificate' not in hostname_check:
        raise ValueError('Certificate hostname mismatch')
    run('openssl', 'x509', '-in', cert, '-noout', '-checkend', '86400')
    if run('openssl', 'x509', '-in', cert, '-pubkey', '-noout') != run('openssl', 'pkey', '-in', key, '-pubout'):
        raise ValueError('Certificate/key mismatch')
    current = base / 'current'
    if current.exists() and all((current / n).read_bytes() == (stage / n).read_bytes() for n in ['fullchain.pem', 'privkey.pem']):
        print('Certificate unchanged')
        sys.exit(0)
    old = os.readlink(current) if current.is_symlink() else None
    pending = base / '.current-new'
    pending.unlink(missing_ok=True)
    pending.symlink_to(stage.name)
    os.replace(pending, current)
    try:
        run('/usr/bin/sing-box', 'check', '-c', '/etc/sing-box/config.json')
        run('systemctl', 'restart', 'sing-box')
        run('systemctl', 'is-active', '--quiet', 'sing-box')
    except Exception:
        if old:
            pending.symlink_to(old)
            os.replace(pending, current)
            subprocess.run(['systemctl', 'restart', 'sing-box'], check=False)
        else:
            current.unlink()
        raise
    print('Certificate installed')
finally:
    current = base / 'current'
    if not current.is_symlink() or os.readlink(current) != stage.name:
        shutil.rmtree(stage)
