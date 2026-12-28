#!/bin/sh
# Installs the ArchMap pre-push hook: on every `git push` it rebuilds
# Docs/ArchMap/archmap.html and, when hand-written flow steps went stale,
# has Claude update them in the background. Run once:
#
#     sh Tools/ArchMap/install_hook.sh            # install
#     sh Tools/ArchMap/install_hook.sh --remove   # uninstall
#
# Safe with an existing pre-push hook: it only adds/removes its own marked line.
set -e
cd "$(git rev-parse --show-toplevel)"
HOOKS="$(git rev-parse --git-path hooks)"
HOOK="$HOOKS/pre-push"
LINE='python3 Tools/ArchMap/archmap_sync.py --hook </dev/null || true  # archmap'

if [ "$1" = "--remove" ]; then
    if [ -f "$HOOK" ]; then
        grep -v '# archmap$' "$HOOK" > "$HOOK.tmp" || true
        mv "$HOOK.tmp" "$HOOK"; chmod +x "$HOOK"
        echo "ArchMap hook removed from $HOOK"
    fi
    exit 0
fi

mkdir -p "$HOOKS"
if [ ! -f "$HOOK" ]; then
    printf '#!/bin/sh\n' > "$HOOK"
fi
if grep -q '# archmap$' "$HOOK"; then
    echo "ArchMap hook already installed in $HOOK"
else
    # if the existing hook ends with `exit`, put our line before it so it still runs
    if tail -n 1 "$HOOK" | grep -q '^exit'; then
        last="$(tail -n 1 "$HOOK")"
        sed '$d' "$HOOK" > "$HOOK.tmp"; printf '%s\n%s\n' "$LINE" "$last" >> "$HOOK.tmp"; mv "$HOOK.tmp" "$HOOK"
    else
        printf '%s\n' "$LINE" >> "$HOOK"
    fi
    echo "ArchMap hook installed in $HOOK"
fi
chmod +x "$HOOK"
