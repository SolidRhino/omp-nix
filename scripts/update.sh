#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

REPO="can1357/oh-my-pi"
API_URL="https://api.github.com/repos/${REPO}/releases/latest"

echo "Fetching latest release from ${REPO}..."
# Shared runner addresses can hit GitHub's anonymous REST limit.
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
  RELEASE_JSON=$(curl -fsSL -H "Authorization: Bearer ${GITHUB_TOKEN}" "${API_URL}")
else
  RELEASE_JSON=$(curl -fsSL "${API_URL}")
fi

# Fail closed on an unexpected response. Never publish a prerelease, branch,
# malformed tag or a tag that could escape the expected GitHub release URL.
TAG=$(jq -er 'select(.draft == false and .prerelease == false) | .tag_name | strings | select(test("^v?[0-9]+\\.[0-9]+\\.[0-9]+$"))' <<<"${RELEASE_JSON}") || {
  echo "Expected an official published stable release tag" >&2
  exit 1
}
VERSION="${TAG#v}"
RELEASE_URL="https://github.com/${REPO}/releases/tag/${TAG}"
api_release_url=$(jq -r '.html_url // empty' <<<"${RELEASE_JSON}")
if [[ -n "$api_release_url" && "$api_release_url" != "$RELEASE_URL" ]]; then
  echo "Unexpected release URL for ${TAG}" >&2
  exit 1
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

# Indexed arrays work with the system Bash on older macOS, too. Every asset
# must exist exactly once and use the exact stable tag in its download URL.
assets=(omp-linux-x64 omp-linux-arm64 omp-darwin-x64 omp-darwin-arm64)
platforms=(linux linux darwin darwin)
architectures=(x86_64 aarch64 x86_64 aarch64)
manifest=$(jq -n --arg version "$VERSION" '{ompVersions: {version: $version, urls: {}}}')

for i in "${!assets[@]}"; do
  asset_name="${assets[i]}"
  matches=$(jq -c --arg name "$asset_name" '[.assets[] | select(.name == $name)]' <<<"${RELEASE_JSON}")
  count=$(jq length <<<"${matches}")
  if [[ "$count" -eq 0 ]]; then
    # The release can exist before every binary is uploaded. Retry later.
    echo "Asset ${asset_name} not published yet in ${TAG}" >&2
    exit 3
  elif [[ "$count" -ne 1 ]]; then
    echo "Duplicate release asset ${asset_name}" >&2
    exit 1
  fi
  asset=$(jq -c '.[0]' <<<"${matches}")
  url=$(jq -er '.browser_download_url | strings' <<<"${asset}")
  expected_url="https://github.com/${REPO}/releases/download/${TAG}/${asset_name}"
  if [[ "$url" != "$expected_url" ]]; then
    echo "Unexpected download URL for ${asset_name}" >&2
    exit 1
  fi

  # GitHub now publishes the SHA-256 of each asset. Convert that digest straight
  # to the SRI Nix expects; there is no need to download four executables merely
  # to hash them. Nix's fixed-output fetch verifies the real bytes at build time.
  # Older releases can omit the digest; only that absence allows prefetching.
  if jq -e '.digest == null or .digest == ""' <<<"${asset}" >/dev/null; then
    echo "No digest for ${asset_name}; prefetching..."
    NIX_HASH=$(nix-prefetch-url --type sha256 "$url" 2>/dev/null)
  else
    NIX_HASH=$(jq -er '.digest | strings | select(test("^sha256:[0-9a-f]{64}$")) | sub("^sha256:"; "")' <<<"${asset}") || {
      echo "Malformed SHA-256 digest for ${asset_name}" >&2
      exit 1
    }
  fi
  SRI_HASH=$(nix hash convert --hash-algo sha256 --to sri "$NIX_HASH")
  if [[ ! "$SRI_HASH" =~ ^sha256-[A-Za-z0-9+/]{43}=$ ]]; then
    echo "Unexpected SRI hash for ${asset_name}" >&2
    exit 1
  fi
  echo "  ${asset_name}: ${SRI_HASH}"
  manifest=$(jq --arg platform "${platforms[i]}" --arg arch "${architectures[i]}" \
    --arg url "$url" --arg hash "$SRI_HASH" \
    '.ompVersions.urls[$platform][$arch] = {url: $url, hash: $hash}' <<<"${manifest}")
done

# Atomically replace the manifest only after all four assets pass validation.
manifest_tmp=$(mktemp ./versions.json.tmp.XXXXXX)
trap 'rm -f "${manifest_tmp}"' EXIT
printf '%s\n' "$manifest" > "${manifest_tmp}"
chmod 644 "${manifest_tmp}"
mv "${manifest_tmp}" versions.json

echo "Updated versions.json to ${VERSION}"

# CI consumes the actual upstream release URL, including whether the tag has v.
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  echo "release_url=${RELEASE_URL}" >> "$GITHUB_OUTPUT"
fi
