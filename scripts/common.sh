# Shared helpers for gcp-free-vps-kit shell commands (source only).

require_option_value() {
  if [ "$#" -lt 2 ] || [ -z "${2:-}" ] || [[ "${2:-}" == --* ]]; then
    echo "ERROR: missing value for $1" >&2
    exit 1
  fi
}

trim_config_value() {
  local value="$1"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s' "$value"
}

# Resolve the per-config state directory. The default config keeps ./local for
# backward compatibility; any other config gets a collision-resistant profile.
resolve_local_dir() {
  local repo_dir="$1" config_file="$2" config_explicit="$3"
  local local_dir="$4" local_dir_explicit="$5"
  if [ "$local_dir_explicit" -eq 1 ]; then
    printf '%s\n' "$local_dir"
    return 0
  fi
  if [ "$config_explicit" -eq 0 ]; then
    printf '%s\n' "${repo_dir}/local"
    return 0
  fi
  local profile
  profile="$(python3 - "$repo_dir" "$config_file" <<'PY'
import hashlib
import os
import re
import sys

repo = os.path.realpath(sys.argv[1])
default = os.path.realpath(os.path.join(repo, "config.env"))
config = os.path.realpath(os.path.expanduser(sys.argv[2]))
if config == default:
    print("")
else:
    name = os.path.basename(config)
    if name.endswith(".env"):
        name = name[:-4]
    stem = re.sub(r"[^A-Za-z0-9._-]", "_", name).strip(".") or "config"
    digest = hashlib.sha256(config.encode("utf-8")).hexdigest()[:10]
    print(f"{stem}-{digest}")
PY
)"
  if [ -n "$profile" ]; then
    printf '%s\n' "${repo_dir}/local/${profile}"
  else
    printf '%s\n' "${repo_dir}/local"
  fi
}

# Parse a config value the way users actually write it:
#   KEY="https://host:7890"   # inline comment   -> https://host:7890
#   KEY='https://host:7890'                      -> https://host:7890
#   KEY=https://host:7890 # comment              -> https://host:7890
#   KEY=abc#def                                  -> abc#def (no space before #)
# Quoted values end at the closing quote; anything after it is ignored.
parse_config_value() {
  local value="$1"
  local q rest inner tail trimmed_tail
  case "$value" in
    \"*|\'*)
      q="${value:0:1}"
      rest="${value:1}"
      case "$rest" in
        *"$q"*)
          inner="${rest%%"$q"*}"
          tail="${rest#"$inner$q"}"
          trimmed_tail="$(trim_config_value "$tail")"
          if [ -z "$trimmed_tail" ] || [[ "$trimmed_tail" == \#* ]]; then
            value="$inner"
          elif [ "${#value}" -ge 2 ] && [ "${value: -1}" = "$q" ]; then
            value="${value:1:${#value}-2}"
          fi
          ;;
        *)
          value="$rest"
          ;;
      esac
      ;;
    *)
      value="${value%%[[:space:]]#*}"
      value="$(trim_config_value "$value")"
      ;;
  esac
  printf '%s' "$value"
}

# Redact userinfo (user:password@) before logging a proxy URL.
redact_proxy_url() {
  printf '%s' "$1" | sed -E 's#(://)[^/[:space:]]+@#\1***@#'
}

# Only http(s)/socks URLs without whitespace are accepted; anything else is
# almost certainly a copy-paste accident and must fail loudly, not silently.
proxy_url_is_valid() {
  [[ "${1:-}" =~ ^(https?|socks5h?)://[^[:space:]\"\'\\]+$ ]]
}

# Strict whitelist parser: no sourcing, no eval, config values cannot execute.
load_config_keys() {
  local file="$1"
  shift
  local allowed=" $* "
  local key value
  [ -f "$file" ] || return 0
  while IFS='=' read -r key value || [ -n "${key:-}" ]; do
    key="$(trim_config_value "$key")"
    value="$(trim_config_value "${value:-}")"
    [ -z "$key" ] && continue
    case "$key" in \#*) continue ;; esac
    value="$(parse_config_value "$value")"
    [ -z "$value" ] && continue
    case "$allowed" in
      *" $key "*) printf -v "$key" '%s' "$value" ;;
    esac
  done < "$file"
}

# Export proxy env vars for gcloud/gsutil when the config file defines
# PROXY_URL. Needed on networks where Google endpoints (accounts.google.com,
# compute.googleapis.com, packages.cloud.google.com, ...) are unreachable.
# Precedence: config file > exported PROXY_URL > GCP_VPS_PROXY_URL.
apply_gcloud_proxy() {
  local file="${1:-}"
  local proxy_url=""
  local env_proxy
  env_proxy="$(trim_config_value "${PROXY_URL:-}")"
  if [ -n "$file" ] && [ -f "$file" ]; then
    local file_proxy=""
    local PROXY_URL=""
    load_config_keys "$file" PROXY_URL
    file_proxy="${PROXY_URL:-}"
    proxy_url="$file_proxy"
  fi
  if [ -z "$proxy_url" ]; then
    proxy_url="$env_proxy"
  fi
  if [ -z "$proxy_url" ]; then
    proxy_url="$(trim_config_value "${GCP_VPS_PROXY_URL:-}")"
  fi
  [ -n "$proxy_url" ] || return 0
  if ! proxy_url_is_valid "$proxy_url"; then
    echo "ERROR: invalid PROXY_URL (expected http(s):// or socks5(h):// URL without spaces or quotes)." >&2
    return 1
  fi
  export HTTPS_PROXY="$proxy_url" HTTP_PROXY="$proxy_url"
  export https_proxy="$proxy_url" http_proxy="$proxy_url"
  echo "INFO: PROXY_URL enabled; Google API traffic goes via $(redact_proxy_url "$proxy_url")"
}
