#!/usr/bin/env bash
# Zero-dependency secret scanner for gcp-free-vps-kit (macOS bash 3.2 compatible).
#
#   ./scripts/check_secrets.sh            # scan every tracked file
#   ./scripts/check_secrets.sh --staged   # scan only staged files (pre-commit)
#   ./scripts/check_secrets.sh FILE...    # scan explicit files
#
# Exit 0 = clean, 1 = potential secret found. Real credentials belong in
# local/ or config.env, both already git-ignored; they must never be committed.
set -euo pipefail

MODE="all"
if [ "${1:-}" = "--staged" ]; then
  MODE="staged"
  shift
fi

# Documentation placeholders and template values that must NOT be flagged.
ALLOW_RE='XXXXXX|<UUID>|<IP>|<PUBLIC_KEY>|<SHORT_ID>|<上述|<你的|<端口>|\$\{|\$\(|1\.2\.3\.4|uuid@|example\.(com|org)'

LIST_TMP="$(mktemp)"
RULES_TMP="$(mktemp)"
trap 'rm -f "$LIST_TMP" "$RULES_TMP"' EXIT

# One rule per line: <label><TAB><extended regex>.
# - Proxy links require an alphanumeric right after "://", so prose like
#   "`vless://`、`ss://`" and templates like "vless://<UUID>" do not match.
# - Billing account regex avoids \b so it also works with BSD grep.
cat > "$RULES_TMP" <<'EOF'
Private key	-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----
Proxy share link	(vless|vmess|trojan|hysteria2|ss)://[A-Za-z0-9]
GitHub token	(ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}
Google API key	AIza[0-9A-Za-z_-]{20,}
AWS access key	AKIA[0-9A-Z]{16}
Slack token	xox[baprs]-[A-Za-z0-9-]{10,}
GCP billing account	(^|[^A-Z0-9])[A-Z0-9]{6}-[A-Z0-9]{6}-[A-Z0-9]{6}([^A-Z0-9]|$)
Hardcoded credential	(PANEL_PASS|API_TOKEN|REALITY_PRIVATE_KEY|PRIVATE_KEY|SECRET_TOKEN|PASSWORD)=["']?[A-Za-z0-9+/_.=-]{12,}
EOF

if [ "$#" -gt 0 ]; then
  printf '%s\n' "$@" > "$LIST_TMP"
elif [ "$MODE" = "staged" ]; then
  git diff --cached --name-only --diff-filter=ACMR > "$LIST_TMP"
else
  git ls-files > "$LIST_TMP"
fi

FOUND=0
while IFS= read -r file; do
  [ -n "$file" ] || continue
  [ -f "$file" ] || continue
  while IFS=$'\t' read -r label pattern; do
    [ -n "${label:-}" ] || continue
    [ -n "${pattern:-}" ] || continue
    # -e is required: patterns like "-----BEGIN ..." would otherwise be parsed
    # as grep options and silently never match.
    hits="$(grep -nI -E -e "$pattern" "$file" 2>/dev/null | grep -v -E "$ALLOW_RE" || true)"
    if [ -n "$hits" ]; then
      FOUND=1
      printf '%s\n' "$hits" | while IFS= read -r hit; do
        printf '  [%s] %s:%s\n' "$label" "$file" "$hit"
      done
    fi
  done < "$RULES_TMP"
done < "$LIST_TMP"

if [ "$FOUND" -ne 0 ]; then
  echo ""
  echo "Potential secrets detected — commit blocked."
  echo "  - Real node links, keys, passwords, QR codes and billing IDs belong in"
  echo "    local/ or config.env (both git-ignored), never in tracked files."
  echo "  - If a hit is a documentation example, use an obvious placeholder such"
  echo "    as <UUID>, <IP> or XXXXXX instead of real-looking data."
  exit 1
fi

echo "check_secrets: no secrets detected."
exit 0
