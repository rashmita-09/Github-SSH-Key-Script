#!/usr/bin/env bash
set -euo pipefail

# GitHub SSH Key Provisioning / Deprovisioning Script
#
# Usage:
#   export GITHUB_TOKEN="your_github_token"
#
#   ./github-ssh-key-manager.sh add
#   ./github-ssh-key-manager.sh remove
#   ./github-ssh-key-manager.sh list
#
# For GitHub Enterprise Server:
#   export GITHUB_API_URL="https://github.company.com/api/v3"
#
# Optional overrides:
#   export KEY_NAME="Ubuntu Laptop"
#   export KEY_PATH="$HOME/.ssh/id_ed25519_github_enterprise"
#   export KEY_ID_FILE="$HOME/.ssh/github_enterprise_key_id"

GITHUB_API_URL="${GITHUB_API_URL:-https://api.github.com}"
GITHUB_API_VERSION="${GITHUB_API_VERSION:-2022-11-28}"

KEY_NAME="${KEY_NAME:-$(hostname)-$(whoami)-$(date +%Y%m%d)}"
SSH_DIR="${SSH_DIR:-$HOME/.ssh}"
KEY_PATH="${KEY_PATH:-$SSH_DIR/id_ed25519_github_enterprise}"
KEY_ID_FILE="${KEY_ID_FILE:-$SSH_DIR/github_enterprise_key_id}"

require_command() {
  local cmd="$1"

  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: Required command not found: $cmd"
    exit 1
  fi
}

require_dependencies() {
  require_command curl
  require_command ssh-keygen
  require_command python3
}

require_token() {
  if [[ -z "${GITHUB_TOKEN:-}" ]]; then
    echo "ERROR: GITHUB_TOKEN is not set."
    echo
    echo "Set it using:"
    echo "  export GITHUB_TOKEN='your_github_token'"
    exit 1
  fi
}

api_call() {
  local method="$1"
  local endpoint="$2"
  local data="${3:-}"

  if [[ -n "$data" ]]; then
    curl -sS -X "$method" \
      -H "Accept: application/vnd.github+json" \
      -H "Authorization: Bearer $GITHUB_TOKEN" \
      -H "X-GitHub-Api-Version: $GITHUB_API_VERSION" \
      -H "Content-Type: application/json" \
      "$GITHUB_API_URL$endpoint" \
      -d "$data"
  else
    curl -sS -X "$method" \
      -H "Accept: application/vnd.github+json" \
      -H "Authorization: Bearer $GITHUB_TOKEN" \
      -H "X-GitHub-Api-Version: $GITHUB_API_VERSION" \
      "$GITHUB_API_URL$endpoint"
  fi
}

generate_key_if_missing() {
  mkdir -p "$SSH_DIR"
  chmod 700 "$SSH_DIR"

  if [[ -f "$KEY_PATH" && -f "$KEY_PATH.pub" ]]; then
    echo "SSH key already exists:"
    echo "  Private key: $KEY_PATH"
    echo "  Public key : $KEY_PATH.pub"
    return
  fi

  echo "SSH key not found."
  echo
  echo "Creating a new SSH key:"
  echo "  Private key: $KEY_PATH"
  echo "  Public key : $KEY_PATH.pub"
  echo

  ssh-keygen -t ed25519 \
    -f "$KEY_PATH" \
    -C "$KEY_NAME" \
    -N ""

  chmod 600 "$KEY_PATH"
  chmod 644 "$KEY_PATH.pub"

  echo
  echo "SSH key created successfully."
}

add_key() {
  require_dependencies
  require_token
  generate_key_if_missing

  local public_key
  public_key="$(cat "$KEY_PATH.pub")"

  echo
  echo "Adding SSH key to GitHub account..."
  echo "Title: $KEY_NAME"

  local payload
  payload="$(PUBLIC_KEY="$public_key" KEY_TITLE="$KEY_NAME" python3 - <<'PY'
import json
import os

print(json.dumps({
    "title": os.environ["KEY_TITLE"],
    "key": os.environ["PUBLIC_KEY"],
}))
PY
)"

  local response
  response="$(api_call POST "/user/keys" "$payload")"

  local key_id
  key_id="$(GITHUB_RESPONSE="$response" python3 - <<'PY'
import json
import os
import sys

try:
    data = json.loads(os.environ["GITHUB_RESPONSE"])
except json.JSONDecodeError:
    print("ERROR: GitHub API returned invalid JSON.")
    print(os.environ["GITHUB_RESPONSE"])
    sys.exit(1)

if "id" not in data:
    print("ERROR: Could not add SSH key.")
    print(json.dumps(data, indent=2))
    sys.exit(1)

print(data["id"])
PY
)"

  echo "$key_id" > "$KEY_ID_FILE"
  chmod 600 "$KEY_ID_FILE"

  echo
  echo "SSH key added successfully."
  echo "GitHub key ID saved to:"
  echo "  $KEY_ID_FILE"
  echo "Key ID:"
  echo "  $key_id"
}

remove_key() {
  require_dependencies
  require_token

  if [[ ! -f "$KEY_ID_FILE" ]]; then
    echo "ERROR: Key ID file not found:"
    echo "  $KEY_ID_FILE"
    echo
    echo "Cannot know which GitHub key to delete."
    echo "Run this to view keys:"
    echo "  $0 list"
    exit 1
  fi

  local key_id
  key_id="$(cat "$KEY_ID_FILE")"

  echo "Deleting GitHub SSH key ID: $key_id"

  local temp_response
  temp_response="$(mktemp)"

  local http_code
  http_code="$(curl -sS -o "$temp_response" -w "%{http_code}" \
    -X DELETE \
    -H "Accept: application/vnd.github+json" \
    -H "Authorization: Bearer $GITHUB_TOKEN" \
    -H "X-GitHub-Api-Version: $GITHUB_API_VERSION" \
    "$GITHUB_API_URL/user/keys/$key_id")"

  if [[ "$http_code" == "204" ]]; then
    echo "GitHub SSH key deleted successfully."
    rm -f "$KEY_ID_FILE"
    rm -f "$temp_response"
  else
    echo "ERROR: Failed to delete GitHub SSH key."
    echo "HTTP status: $http_code"
    cat "$temp_response"
    rm -f "$temp_response"
    exit 1
  fi
}

list_keys() {
  require_dependencies
  require_token

  echo "Listing SSH keys on GitHub account..."
  echo

  local response
  response="$(api_call GET "/user/keys")"

  GITHUB_RESPONSE="$response" python3 - <<'PY'
import json
import os
import sys

try:
    data = json.loads(os.environ["GITHUB_RESPONSE"])
except json.JSONDecodeError:
    print("ERROR: GitHub API returned invalid JSON.")
    print(os.environ["GITHUB_RESPONSE"])
    sys.exit(1)

if isinstance(data, dict) and "message" in data:
    print(json.dumps(data, indent=2))
    sys.exit(1)

if not data:
    print("No SSH keys found.")
    sys.exit(0)

for key in data:
    print(f"ID     : {key.get('id')}")
    print(f"Title  : {key.get('title')}")
    print(f"Created: {key.get('created_at')}")
    print(f"Key    : {key.get('key', '')[:80]}...")
    print("-" * 60)
PY
}

print_usage() {
  echo "Usage:"
  echo "  $0 add"
  echo "  $0 remove"
  echo "  $0 list"
  echo
  echo "Required:"
  echo "  export GITHUB_TOKEN='your_github_token'"
  echo
  echo "Optional:"
  echo "  export GITHUB_API_URL='https://api.github.com'"
  echo "  export GITHUB_API_URL='https://github.company.com/api/v3'"
  echo "  export KEY_NAME='Ubuntu Laptop'"
  echo "  export KEY_PATH='\$HOME/.ssh/id_ed25519_github_enterprise'"
  echo "  export KEY_ID_FILE='\$HOME/.ssh/github_enterprise_key_id'"
}

case "${1:-}" in
  add)
    add_key
    ;;
  remove|delete)
    remove_key
    ;;
  list)
    list_keys
    ;;
  -h|--help|help|"")
    print_usage
    ;;
  *)
    echo "ERROR: Unknown command: $1"
    echo
    print_usage
    exit 1
    ;;
esac
