#!/bin/bash
set -euo pipefail

WORK_DIR=$(pwd)

BUILD_KEY=${BUILD_KEY:-"$WORK_DIR/key-build"}
BUILD_KEY_APK_SEC=${BUILD_KEY_APK_SEC:-"$WORK_DIR/private-key.pem"}
PAGES_DIR="${WORK_DIR}/public"
PACKAGES_DIR="${PAGES_DIR}/packages"
ENTWARE_DIR="${PACKAGES_DIR}/entware"
OPENWRT_IPK_DIR="${PACKAGES_DIR}/openwrt/snapshots-ipk"
OPENWRT_APK_DIR="${PACKAGES_DIR}/openwrt/snapshots-apk"

download_latest_release() {
  local repo="$1" package="${1##*/}" url digest pattern
  local auth=()
  [ -n "${GITHUB_TOKEN:-}" ] && auth=(-H "Authorization: Bearer ${GITHUB_TOKEN}")

  echo "Fetching stable packages from ${repo}"
  curl -fsSL --retry 3 "${auth[@]}" "https://api.github.com/repos/${repo}/releases/latest" |
    jq -er '.assets[] | select(.name | test("_(entware|openwrt(-[0-9.]+)?)_.*\\.(ipk|apk)$")) |
            [.browser_download_url, .digest] | @tsv' |
    while IFS=$'\t' read -r url digest; do
      curl -fsSLO --retry 3 --max-time 300 "${url}"
      if [[ "${digest}" == sha256:* ]]; then
        echo "${digest#sha256:}  ${url##*/}" | sha256sum -c -
      fi
    done

  # Release assets are uploaded in parallel. Don't replace a whole feed with an empty one.
  for pattern in 'entware_*.ipk' 'openwrt*.ipk' 'openwrt*.apk'; do
    if ! compgen -G "${package,,}_*_${pattern}" >/dev/null; then
      echo "Missing $pattern in $repo" >&2
      exit 1
    fi
  done
}

DOWNLOAD_DIR=$(mktemp -d)
trap 'rm -rf "$DOWNLOAD_DIR"' EXIT
cd "${DOWNLOAD_DIR}"
download_latest_release "MagiTrickle/MagiTrickle"
download_latest_release "MagiTrickle/mt-c"

for ipk in *.ipk; do
  arch=$(tar -xOf "${ipk}" ./control.tar.gz | tar -xzOf - ./control | awk '/^Architecture:/ {print $2}')
  case "${ipk}" in
    *_entware_*)
      # The Entware SDK reports the base architecture for Keenetic too.
      if [[ "${ipk}" == *_kn.ipk ]]; then
        arch="${arch%_kn}_kn"
      fi
      dir="${ENTWARE_DIR}"
      ;;
    *_openwrt_*.ipk|*_openwrt-*.ipk) dir="${OPENWRT_IPK_DIR}" ;;
  esac
  if [[ ! "$arch" =~ ^[a-zA-Z0-9] || "$ipk" != *"_${arch}.ipk" ]]; then
    echo "Unexpected architecture '$arch' in $ipk" >&2
    exit 1
  fi
  mkdir -p "$dir/$arch"
  mv "$ipk" "$dir/$arch/"
done

for apk in *.apk; do
  adbdump=$(apk --allow-untrusted adbdump "${apk}")
  arch=$(awk '/^  arch:/ {print $2; exit}' <<< "${adbdump}")
  name=$(awk '/^  name:/ {print $2; exit}' <<< "${adbdump}")
  version=$(awk '/^  version:/ {print $2; exit}' <<< "${adbdump}")
  if [[ ! "$arch" =~ ^[a-zA-Z0-9] || -z "$version" || "$apk" != "${name}_"*"_${arch}.apk" || "$version" == */* ]]; then
    echo "Invalid package metadata: $apk" >&2
    exit 1
  fi
  dest="${OPENWRT_APK_DIR}/${arch}"
  mkdir -p "${dest}"
  mv "${apk}" "${dest}/${name}-${version}.apk"
done

# Generating sign keys
if [ ! -s "${BUILD_KEY}" ]; then
  python3 "${WORK_DIR}/usign.py" -G -s "${BUILD_KEY}" -p "${BUILD_KEY}.pub" -c "MagiTrickle key"
fi

if [ ! -s "${BUILD_KEY_APK_SEC}" ]; then
  openssl ecparam -name prime256v1 -genkey -noout -out "${BUILD_KEY_APK_SEC}"
fi

# Generate Packages files
for dir in "$ENTWARE_DIR"/* "$OPENWRT_IPK_DIR"/*; do
  [[ -d "$dir" ]] || continue
  cd "$dir"
  opkg-make-index -f --checksum sha256 . > Packages
  rm -f Packages.stamps
  ipks=(*.ipk)
  if [[ $(grep -c '^Package: ' Packages) != "${#ipks[@]}" ]]; then
    echo "Incomplete IPK index in $dir" >&2
    exit 1
  fi
  if [[ "$dir" == *_kn ]]; then
    # Let opkg prefer the Keenetic feed even if both feeds are configured.
    sed -i "s/^Architecture: .*/Architecture: ${dir##*/}/" Packages
  fi
  if [[ "$dir" == "$ENTWARE_DIR"/* ]]; then
    gzip -9nc Packages > Packages.gz
    continue
  fi

  # Applying padding in "Packages" to workaround usign SHA-512 bug!
  case $(( (64 + $(stat -L -c%s Packages)) % 128 )) in
    110|111)
      printf '\n\n' >> Packages
      ;;
  esac

  gzip -9nc Packages > Packages.gz
  python3 "${WORK_DIR}/usign.py" -S -m Packages -s "${BUILD_KEY}"
done

for arch in "${OPENWRT_APK_DIR}"/*/; do
  cd "${arch}"
  apk --allow-untrusted mkndx --root . --sign "${BUILD_KEY_APK_SEC}" --output packages.adb ./*.apk
done

python3 "${WORK_DIR}/gen_index.py" "${PAGES_DIR}"
