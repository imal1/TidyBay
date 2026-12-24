#!/bin/bash
# Stable local signature for repeat builds on the release Mac. This does not
# confer Developer ID trust. Never add the certificate as a trust root.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
vault="$HOME/Library/Application Support/TidyBay Release"
service=io.github.imal1.TidyBay.local-release
archive="$vault/identity.p12"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/TidyBay-sign.XXXXXXXX")"
keychain="$tmp/release.keychain-db"
created=0
cleanup_signing() {
    if [[ "$created" == 1 ]]; then /usr/bin/security delete-keychain "$keychain"; fi
    rm -rf "$tmp"
}
trap cleanup_signing EXIT

if [[ "${1:-}" == --init ]]; then
    if [[ -e "$archive" ]] || /usr/bin/security find-generic-password -a codesign -s "$service" >/dev/null 2>&1; then
        echo "已有本地签名凭据，拒绝覆盖。" >&2
        exit 1
    fi
    mkdir -p "$vault"
    password="$(openssl rand -hex 32)"
    openssl req -x509 -newkey rsa:3072 -sha256 -days 3650 -subj '/CN=TidyBay Local Release Signing' \
        -addext 'basicConstraints=critical,CA:false' -addext 'keyUsage=critical,digitalSignature' \
        -addext 'extendedKeyUsage=critical,codeSigning' -keyout "$tmp/key.pem" -out "$tmp/cert.pem" \
        -passout fd:3 3<<<"$password"
    openssl pkcs12 -legacy -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
        -passin fd:3 -passout fd:4 -out "$tmp/identity.p12" 3<<<"$password" 4<<<"$password"
    printf 'add-generic-password -a codesign -s %s -w %s -T /usr/bin/security\n' "$service" "$password" | /usr/bin/security -i
    [[ "$(/usr/bin/security find-generic-password -s "$service" -a codesign -w)" == "$password" ]]
    install -m 600 "$tmp/identity.p12" "$archive"
    openssl x509 -in "$tmp/cert.pem" -noout -fingerprint -sha256
    exit 0
fi
if [[ ! -f "$archive" ]]; then
    echo "本机缺少签名身份，请恢复原发布凭据。" >&2
    exit 1
fi

# Only a one-use keychain is unlocked and given a signing ACL. Leave the
# user's login keychain and the system trust settings unchanged.
app="$PWD/dist/TidyBay.app"
codesign --verify --deep --strict "$app"
password="$(/usr/bin/security find-generic-password -a codesign -s "$service" -w)"
session="$(openssl rand -hex 32)"
openssl pkcs12 -legacy -in "$archive" -passin fd:3 -passout fd:4 -out "$tmp/combined.pem" \
    3<<<"$password" 4<<<"$session"
unset password
openssl pkcs12 -legacy -export -in "$tmp/combined.pem" -out "$tmp/sign.p12" \
    -passin fd:3 -passout fd:4 3<<<"$session" 4<<<"$session"
identity="$(openssl pkcs12 -legacy -in "$tmp/sign.p12" -passin fd:3 -nokeys 3<<<"$session" |
    openssl x509 -noout -fingerprint -sha1 | cut -d= -f2 | tr -d ':')"
[[ "${#identity}" == 40 ]]
/usr/bin/security create-keychain -p "$session" "$keychain"
created=1
/usr/bin/security unlock-keychain -p "$session" "$keychain"
/usr/bin/security import "$tmp/sign.p12" -f pkcs12 -k "$keychain" -P "$session" -T /usr/bin/codesign
/usr/bin/security set-key-partition-list -S apple-tool:,apple: -s -k "$session" "$keychain" >/dev/null
sign_bundle() {
    /usr/bin/codesign --force --keychain "$keychain" --timestamp=none --sign "$identity" "$1"
}
if [[ -x "$app/Contents/Helpers/rclone" ]]; then sign_bundle "$app/Contents/Helpers/rclone"; fi
sign_bundle "$app/Contents/Library/LoginItems/TidyBay Trash Reminder.app"
sign_bundle "$app"
codesign --verify --strict --deep "$app"
codesign -d -r- "$app"
