#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

REPO="can1357/oh-my-pi"
API_URL="https://api.github.com/repos/${REPO}/releases/latest"

echo "Fetching latest release from ${REPO}..."
# Unauthenticated REST calls are capped at 60/hour per IP, which the shared
# hosted-runner addresses exhaust; CI then dies with `curl: (22) 403`. Use the
# workflow token when it is present and stay unauthenticated locally.
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
  if ! RELEASE_JSON=$(curl -fsSL -H "Authorization: Bearer ${GITHUB_TOKEN}" "${API_URL}"); then
    echo "Failed to fetch ${API_URL} with GITHUB_TOKEN set." >&2
    exit 1
  fi
elif ! RELEASE_JSON=$(curl -fsSL "${API_URL}"); then
  echo "Failed to fetch ${API_URL} anonymously; 403 means the 60/hour rate limit was hit." >&2
  exit 1
fi

TAG=$(echo "${RELEASE_JSON}" | jq -r '.tag_name')
VERSION="${TAG#v}"

# Upstream tags are inconsistently prefixed, so never rebuild the URL from
# VERSION. Prefer the API's own html_url and fall back to the exact tag.
RELEASE_URL=$(echo "${RELEASE_JSON}" | jq -r '.html_url // empty')
if [[ -z "$RELEASE_URL" ]]; then
  RELEASE_URL="https://github.com/${REPO}/releases/tag/${TAG}"
fi

if [[ -f versions.json ]]; then
  CURRENT_VERSION=$(jq -r '.ompVersions.version' versions.json)
else
  CURRENT_VERSION=""
fi

if [[ "$VERSION" == "$CURRENT_VERSION" ]]; then
  echo "Already up to date: ${VERSION}"
  exit 0
fi

echo "New version found: ${VERSION}"

declare -A ASSET_MAP=(
  ["omp-linux-x64"]="linux.x86_64"
  ["omp-linux-arm64"]="linux.aarch64"
  ["omp-darwin-x64"]="darwin.x86_64"
  ["omp-darwin-arm64"]="darwin.aarch64"
)

declare -A URLS
declare -A HASHES

for asset_name in "${!ASSET_MAP[@]}"; do
  url=$(echo "${RELEASE_JSON}" | jq -r ".assets[] | select(.name == \"${asset_name}\") | .browser_download_url")
  if [[ -z "$url" ]]; then
    # Upstream creates the release before uploading assets. Exit 3 tells CI to
    # skip this run and retry later instead of going red.
    echo "Asset ${asset_name} not published yet in ${TAG}" >&2
    exit 3
  fi

  echo "Computing hash for ${asset_name}..."
  NIX_HASH=$(nix-prefetch-url --type sha256 "$url" 2>/dev/null)
  SRI_HASH=$(nix hash convert --hash-algo sha256 --to sri "$NIX_HASH")

  key="${ASSET_MAP[$asset_name]}"
  URLS[$key]="$url"
  HASHES[$key]="$SRI_HASH"
  echo "  ${asset_name}: ${SRI_HASH}"
done

# Write to a temp file and rename so an interrupted run cannot truncate the
# manifest: `> versions.json` would empty it before jq even starts. mktemp also
# avoids reopening a stale file or symlink left behind by an earlier run, and
# creates it O_EXCL; the chmod restores the repo's 0644 mode after the rename.
manifest_tmp=$(mktemp ./versions.json.tmp.XXXXXX)
trap 'rm -f "${manifest_tmp}"' EXIT

jq -n \
  --arg version "$VERSION" \
  --arg linux_x64_url "${URLS[linux.x86_64]}" \
  --arg linux_x64_hash "${HASHES[linux.x86_64]}" \
  --arg linux_arm64_url "${URLS[linux.aarch64]}" \
  --arg linux_arm64_hash "${HASHES[linux.aarch64]}" \
  --arg darwin_x64_url "${URLS[darwin.x86_64]}" \
  --arg darwin_x64_hash "${HASHES[darwin.x86_64]}" \
  --arg darwin_arm64_url "${URLS[darwin.aarch64]}" \
  --arg darwin_arm64_hash "${HASHES[darwin.aarch64]}" \
  '{
    ompVersions: {
      version: $version,
      urls: {
        linux: {
          x86_64: { url: $linux_x64_url, hash: $linux_x64_hash },
          aarch64: { url: $linux_arm64_url, hash: $linux_arm64_hash }
        },
        darwin: {
          x86_64: { url: $darwin_x64_url, hash: $darwin_x64_hash },
          aarch64: { url: $darwin_arm64_url, hash: $darwin_arm64_hash }
        }
      }
    }
  }' > "${manifest_tmp}"

chmod 644 "${manifest_tmp}"
mv "${manifest_tmp}" versions.json

echo "Updated versions.json to ${VERSION}"

# CI consumes this to link the changelog from the update commit.
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  echo "release_url=${RELEASE_URL}" >> "$GITHUB_OUTPUT"
fi