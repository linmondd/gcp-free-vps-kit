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
# Keep this narrow: never whitelist broad domains, IPs, or shell expressions line-wide.
ALLOW_RE='XXXXXX|<UUID>|<IP>|<PUBLIC_KEY>|<SHORT_ID>|<上述|<你的|<端口>|@<IP>'

LIST_TMP="$(mktemp)"
RULES_TMP="$(mktemp)"
trap 'rm -f "$LIST_TMP" "$RULES_TMP"' EXIT

# One rule per line: <label><TAB><flags (- or i)><TAB><extended regex>.
# - Proxy links require an alphanumeric right after "://", so prose like
#   "`vless://`、`ss://`" and templates like "vless://<UUID>" do not match.
# - Billing account regex avoids \b so it also works with BSD grep.
cat > "$RULES_TMP" <<'EOF'
Private key	-	-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----
Proxy share link	i	(vless|vmess|trojan|hysteria2|hy2|tuic|ssr|ss)://[A-Za-z0-9]
Authenticated proxy URL	i	(https?|socks5h?)://[^/@[:space:]]+:[^/@[:space:]]+@
GitHub token	-	(ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}
Google API key	-	AIza[0-9A-Za-z_-]{20,}
AWS access key	-	AKIA[0-9A-Z]{16}
Slack token	-	xox[baprs]-[A-Za-z0-9-]{10,}
GCP billing account	-	(^|[^A-Z0-9])[A-Z0-9]{6}-[A-Z0-9]{6}-[A-Z0-9]{6}([^A-Z0-9]|$)
Hardcoded credential	-	(PANEL_PASS|API_TOKEN|REALITY_PRIVATE_KEY|PRIVATE_KEY|SECRET_TOKEN|PASSWORD|panel_pass|api_token)["']?[[:space:]]*[:=][[:space:]]*["']?[^[:space:]"']{12,}
EOF

if [ "$#" -gt 0 ]; then
  printf '%s\n' "$@" > "$LIST_TMP"
else
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  cd "$REPO_ROOT"
  if [ "$MODE" = "staged" ]; then
    git -c core.quotepath=false diff --cached --name-only --diff-filter=ACMR > "$LIST_TMP"
  else
    git -c core.quotepath=false ls-files > "$LIST_TMP"
  fi
fi

FOUND=0
while IFS= read -r file; do
  [ -n "$file" ] || continue
  if [ "$MODE" = "staged" ]; then
    git cat-file -e ":$file" 2>/dev/null || continue
  else
    [ -f "$file" ] || continue
  fi
  while IFS=$'\t' read -r label flags pattern; do
    [ -n "${label:-}" ] || continue
    [ -n "${pattern:-}" ] || continue
    grep_opts="-nI -E"
    if [ "$flags" = "i" ]; then
      grep_opts="-nI -i -E"
    fi
    # -e is required: patterns like "-----BEGIN ..." would otherwise be parsed
    # as grep options and silently never match.
    if [ "$MODE" = "staged" ]; then
      # shellcheck disable=SC2086
      hits="$(git show ":$file" 2>/dev/null | grep $grep_opts -e "$pattern" 2>/dev/null | grep -v -E "$ALLOW_RE" || true)"
    else
      # shellcheck disable=SC2086
      hits="$(grep $grep_opts -e "$pattern" -- "$file" 2>/dev/null | grep -v -E "$ALLOW_RE" || true)"
    fi
    # Ignore shell variable expansions and unquoted env.* references ONLY on
    # credential assignment lines so they never bypass proxy links or tokens.
    if [ "$label" = "Hardcoded credential" ] && [ -n "$hits" ]; then
      hits="$(printf '%s\n' "$hits" | grep -v -E '(PANEL_PASS|API_TOKEN|REALITY_PRIVATE_KEY|PRIVATE_KEY|SECRET_TOKEN|PASSWORD|panel_pass|api_token)["'\'']?[[:space:]]*[:=][[:space:]]*(["'\'']?\$([{(]|[A-Za-z_])|env\.[A-Z0-9_]+([,}]|[[:space:]]|$))' || true)"
    fi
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
