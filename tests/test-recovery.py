import os
import shutil
import subprocess
import tempfile
from pathlib import Path


SCRIPTS = Path(__file__).resolve().parents[1] / 'scripts'


def executable(path, text):
    path.write_text('#!/bin/sh\nset -eu\n' + text)
    path.chmod(0o755)


with tempfile.TemporaryDirectory() as temp_dir:
    directory = Path(temp_dir)
    manager = directory / 'tunnel-manager.sh'
    ready = directory / 'ready'
    manager.write_text((SCRIPTS / manager.name).read_text().replace('/tmp/tunnel-ready', str(ready)))
    shutil.copy(SCRIPTS / 'external-setup.sh', directory)
    executable(directory / 'tunnel-setup.sh', '''
        echo setup >> "$EVENTS"
        test "$(grep -c ^setup "$EVENTS")" != 2
    ''')
    (directory / 'ssh-access.sh').write_text('''
        remote() {
          echo check >> "$EVENTS"
          case "$(grep -c ^check "$EVENTS")" in
            2) return 255 ;;
            4) FORWARDING=0 sh -c "$1" ;;
            6) WG_PRESENT=0 sh -c "$1" ;;
            8) HTTPS_RULE=0 sh -c "$1" ;;
            *) sh -c "$1" ;;
          esac
        }
    ''')
    executable(directory / 'cat', 'echo "${FORWARDING:-1}"\n')
    executable(directory / 'ip', 'test "${WG_PRESENT:-1}" = 1 && echo "10.42.0.2/24"\n')
    executable(directory / 'wg', '''
        case "$3" in
            public-key|peers) echo fake-key ;;
            allowed-ips) printf '%s\\t%s/32\\n' "$INTERNAL_PUBKEY" "$INTERNAL_PRIVATE_IP" ;;
            listen-port) echo 51820 ;;
            *) exit 2 ;;
        esac
    ''')
    executable(directory / 'iptables', '''
        test "$4" = -C
        case "$*" in
            *"--dport 443 -j DNAT"*) test "${HTTPS_RULE:-1}" = 1 ;;
        esac
    ''')
    executable(directory / 'sleep', '''
        if [ -f "$READY" ]; then echo ready; else echo unready; fi >> "$EVENTS"
        if [ "$(grep -c '^check$' "$EVENTS")" -eq 9 ]; then kill -TERM "$PPID"; fi
    ''')
    events = directory / 'events'
    env = dict(os.environ, PATH=f'{directory}:{os.environ["PATH"]}',
               PORTS='80:192.0.2.1:10080:tcp,443:192.0.2.1:10443:tcp',
               INTERNAL_PRIVATE_IP='10.42.0.1', EXTERNAL_PRIVATE_IP='10.42.0.2',
               EVENTS=str(events), READY=str(ready))
    result = subprocess.run(['bash', manager], env=env, capture_output=True, text=True, timeout=5)
    assert result.returncode == -15, result.stderr
    assert events.read_text().splitlines() == [
        'setup', 'check', 'ready', 'check', 'unready', 'check', 'ready',
        'check', 'unready', 'setup', 'unready', 'setup', 'check', 'ready',
        'check', 'unready', 'setup', 'check', 'ready',
        'check', 'unready', 'setup', 'check', 'ready',
    ]
