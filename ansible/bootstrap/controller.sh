#!/usr/bin/env bash
set -euo pipefail
sudo -n dnf -y install python3.12 python3.12-pip
umask 077
install -d -m 0700 "$HOME/.ssh" "$HOME/.local/share/infra-lab"
if [[ ! -x "$HOME/.local/share/infra-lab/venv/bin/python" ]]; then
  python3.12 -m venv "$HOME/.local/share/infra-lab/venv"
fi
"$HOME/.local/share/infra-lab/venv/bin/python" -m pip install --disable-pip-version-check -r "$1"
python3.12 - <<'PY'
from pathlib import Path
from secrets import token_urlsafe
from subprocess import check_output

state = Path.home() / '.local/share/infra-lab'
for role in ('web', 'db'):
    credential = state / f'{role}-sudo.secret'
    try:
        with credential.open('x') as secret:
            secret.write(token_urlsafe(32) + '\n')
    except FileExistsError:
        pass
    digest = state / f'{role}-sudo-hash.secret'
    if not digest.exists():
        with credential.open('rb') as secret:
            result = check_output(['openssl', 'passwd', '-6', '-stdin'], stdin=secret)
        digest.write_bytes(result)
PY
if [[ ! -f "$HOME/.ssh/infra-lab-ed25519" ]]; then
  ssh-keygen -q -t ed25519 -N '' -C infra-lab-ansible -f "$HOME/.ssh/infra-lab-ed25519"
fi
ssh-keygen -y -f "$HOME/.ssh/infra-lab-ed25519" | cut -d ' ' -f 1,2 | sed 's/$/ infra-lab-ansible/' >"$HOME/.ssh/infra-lab-ed25519.pub"
