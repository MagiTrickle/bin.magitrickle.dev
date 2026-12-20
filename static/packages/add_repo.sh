#!/bin/sh
set -e

base=https://bin.magitrickle.dev/packages

check_index() {
  wget -qO- "$1" >/dev/null || {
    echo "Не удалось загрузить индекс пакетов для $arch" >&2
    exit 1
  }
}

install_key() {
  wget -qO "$2.tmp" "$1" && [ -s "$2.tmp" ] || {
    rm -f "$2.tmp"
    echo "Не удалось загрузить ключ репозитория" >&2
    exit 1
  }
  mv "$2.tmp" "$2"
}

if [ -f /etc/openwrt_release ]; then
  . /etc/openwrt_release
  arch="${DISTRIB_ARCH:?}"
  if [ -x /bin/opkg ]; then
    url="$base/openwrt/snapshots-ipk"
    check_index "$url/$arch/Packages.gz"
    mkdir -p /etc/opkg/keys
    install_key "$url/6cef96cd3b8f66b0.pub" /etc/opkg/keys/6cef96cd3b8f66b0
    echo "src/gz magitrickle_$arch $url/$arch" > /etc/opkg/magitrickle.conf
  elif [ -x /usr/bin/apk ]; then
    url="$base/openwrt/snapshots-apk"
    check_index "$url/$arch/packages.adb"
    mkdir -p /etc/apk/keys /etc/apk/repositories.d
    install_key "$url/magitrickle.pub.pem" /etc/apk/keys/magitrickle.pem
    echo "$url/$arch/packages.adb" > /etc/apk/repositories.d/magitrickle.list
  else
    echo "Не найден opkg или apk" >&2
    exit 1
  fi
elif [ -f /opt/etc/entware_release ]; then
  arch=""
  while read -r _ candidate _; do
    case "$candidate" in
      aarch64-3.10_kn|mips-3.4_kn|mipsel-3.4_kn) arch="$candidate"; break ;;
      aarch64-3.10|armv7-3.2|mips-3.4|mipsel-3.4|x64-3.2) arch="$candidate" ;;
    esac
  done <<EOF
$(/opt/bin/opkg print-architecture)
EOF
  if [ -z "$arch" ]; then
    echo "Не найдена поддерживаемая архитектура Entware" >&2
    exit 1
  fi

  url="http://bin.magitrickle.dev/packages/entware/$arch"
  check_index "$url/Packages.gz"
  mkdir -p /opt/etc/opkg
  echo "src/gz magitrickle_$arch $url" > /opt/etc/opkg/magitrickle.conf
else
  echo "Не удалось определить платформу" >&2
  exit 1
fi

echo "Репозиторий MagiTrickle для $arch добавлен."
