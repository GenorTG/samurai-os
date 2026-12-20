#!/usr/bin/env bash
# The "Shell, PKGBUILD and workflow checks" CI job, in one place. CI, ci/release-beta.sh and the
# pre-push hook all run this file, so a push cannot fail on GitHub for something not seen here.
# Needs shellcheck or docker, python3 with PyYAML, and reuse (installed into build/ when missing).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

SHELLCHECK_VERSION=v0.11.0
sc() {
    if command -v shellcheck >/dev/null; then shellcheck "$@"
    else docker run --rm -v "$PWD:/mnt:ro" -w /mnt "koalaman/shellcheck:$SHELLCHECK_VERSION" "$@"; fi
}

echo "== bash -n"
n=0
own=() others=()
while IFS= read -r f; do
    [ -f "$f" ] || continue   # iso/airootfs carries dangling symlinks on purpose
    line="$(head -c 200 "$f" | head -1 | tr -d '\0')"
    case "$f" in
    ci/*.sh|ci/check-no-epoch|ci/check-no-shadowing|ci/check-keyring|scripts/install-hooks.sh|scripts/git-hooks/*|pkgbuilds/samurai-release/samurai-apply-os-release)
        own+=("$f") ;;
    ci/*|scripts/*) ;;
    *) if [[ "$line" =~ ^#!.*[/\ ](ba)?sh([\ ]|$) ]]; then others+=("$f"); fi ;;
    esac
    if [[ "$line" =~ ^#!.*[/\ ](ba)?sh([\ ]|$) ]]; then bash -n "$f"; n=$((n + 1)); fi
done < <(git ls-files)
echo "bash -n OK on $n scripts"

echo "== shellcheck (warnings fail in ci/, scripts/; errors fail everywhere)"
sc -S warning -x "${own[@]}"
sc -S error "${others[@]}"

echo "== Python byte-compile"
while IFS= read -r f; do
    [ -f "$f" ] || continue
    case "$f" in *.py) ;; *) head -c 200 "$f" | head -1 | tr -d '\0' | grep -qE '^#!.*python' || continue ;; esac
    python3 -I -c 'import sys; compile(open(sys.argv[1], "rb").read(), sys.argv[1], "exec")' "$f"
done < <(git ls-files)

echo "== workflows parse and pin every action"
python3 -I - .github/workflows/*.yml <<'PY'
import re, sys, yaml
bad = 0
for path in sys.argv[1:]:
    with open(path) as fh:
        yaml.safe_load(fh)
    for n, line in enumerate(open(path), 1):
        # only the YAML key, not text that happens to contain "uses:"
        m = re.match(r"\s*-?\s*uses:\s*([^\s#]+)", line)
        if m and not m.group(1).startswith("./"):
            if not re.search(r"@[0-9a-f]{40}\s*#\s*v?\d", line):
                print(f"{path}:{n}: action not pinned to a commit SHA with a version comment: {line.strip()}")
                bad += 1
sys.exit(1 if bad else 0)
PY

echo "== repo rules"
ci/test-repo-checks.sh
ci/check-keyring

echo "== REUSE"
reuse=(reuse)
if ! command -v reuse >/dev/null; then
    [ -x build/reuse-venv/bin/reuse ] || { python3 -m venv build/reuse-venv && build/reuse-venv/bin/pip install -q "reuse[charset-normalizer]"; }
    reuse=(build/reuse-venv/bin/reuse)
fi
"${reuse[@]}" lint

echo "== site"
python3 -I ci/check-site.py site/index.html
echo "==> all checks passed"
