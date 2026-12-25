#!/bin/bash
# Downloads the parts Stash is built on: Python for iOS (built by BeeWare), yt-dlp and its helpers.
# Each one is a fixed version and is checked before it's installed.
set -euo pipefail
cd "$(dirname "$0")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# fetch <url> <sha256> <file>
fetch() {
  curl -fL --progress-bar -o "$work/$3" "$1"
  echo "$2  $work/$3" | shasum -a 256 -c - >/dev/null || { echo "$1 doesn't match the expected file. It wasn't installed."; exit 1; }
}

if [ ! -d Vendor/Python.xcframework ]; then
  echo "Downloading Python for iOS…"
  fetch "https://github.com/beeware/Python-Apple-support/releases/download/3.14-b16/Python-3.14-iOS-support.b16.tar.gz" \
    "6325ff19b7ec06d0d90b882903d24000ff6935f1e8936674a100c6115cca26f2" python.tar.gz
  mkdir "$work/python"
  tar xzf "$work/python.tar.gz" -C "$work/python"
  mv "$work/python/Python.xcframework" Vendor/
fi

if [ ! -d PythonApp/app_packages ]; then
  echo "Downloading yt-dlp…"
  mkdir "$work/app_packages"
  fetch "https://files.pythonhosted.org/packages/c8/b0/648ddb4e9c0a03af66f85e363f8034def1ca281c48e73118238e00676299/yt_dlp-2026.12.12-py3-none-any.whl" \
    "76b13e5485f34841bf10807be1103bb9d8e0551c0aef9aedbfd0e8eb69d9d974" 0.whl
  unzip -q "$work/0.whl" -d "$work/app_packages"
  fetch "https://files.pythonhosted.org/packages/96/5b/283da7401a1450e3da44781dc95c6877ffb66769094e4cccf2a3f5443a66/yt_dlp_ejs-0.9.0-py3-none-any.whl" \
    "26645e3c6ef8cf9fe1ecd99fbbc56c4e2571ee00d0e405bf042b8ceeed55659b" 1.whl
  unzip -q "$work/1.whl" -d "$work/app_packages"
  fetch "https://files.pythonhosted.org/packages/32/d1/a3652fe2c19134d0d15922177821d863cbd7e842d53a21bbe7e8e3a1b5ac/certifi-2026.10.23-py3-none-any.whl" \
    "e9b54de76e530bb6cf0ccd036787103acb58fd42ba930ea8bf948ddbaa2f61d1" 2.whl
  unzip -q "$work/2.whl" -d "$work/app_packages"
  rm -rf "$work/app_packages"/*.data
  mv "$work/app_packages" PythonApp/
fi

echo "Done. Open Stash.xcodeproj in Xcode."
