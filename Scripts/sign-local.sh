#!/bin/bash
set -euo pipefail
umask 077

bundle=$1
work=$2
cache="$HOME/Library/Caches/fr.lumafr.declic"
identity_dir="$HOME/Library/Application Support/fr.lumafr.declic/Signing"
identity="$identity_dir/identity.pem"

# Only the build uses rcodesign. These are the publisher's SHA256SUMS for 0.29.0.
case "$(uname -m)" in
    arm64) arch=aarch64; digest=d1a532150adaf90048260d76359261aa716abafc45c53c5dc18845029184334a ;;
    x86_64) arch=x86_64; digest=14ef11bedd51a8d95eafd767939ae96d5900e5a61511bef75bb21db6e7c74140 ;;
    *) echo "Architecture de signature non prise en charge." >&2; exit 1 ;;
esac
package="apple-codesign-0.29.0-$arch-apple-darwin"
archive="$cache/$package.tar.gz"
valid_archive() { [[ -f "$1" && "$(shasum -a 256 < "$1" | awk '{print $1}')" == "$digest" ]]; }
if ! valid_archive "$archive"; then
    release="https://github.com/indygreg/apple-platform-rs/releases/download/apple-codesign/0.29.0"
    curl --fail --silent --show-error --location --retry 2 "$release/$package.tar.gz" -o "$work/signer.tar.gz"
    valid_archive "$work/signer.tar.gz" || { echo "Empreinte de l’outil de signature incorrecte." >&2; exit 1; }
    mv "$work/signer.tar.gz" "$archive"
fi
tar -xzf "$archive" -C "$work" "$package/rcodesign"

if [[ ! -f "$identity" ]]; then
    install -d -m 700 "$identity_dir"
    combined=$(mktemp "$identity_dir/.initial.XXXXXX")
    trap 'rm -f "$combined"' EXIT
    cat > "$work/certificate.conf" <<'CERT'
[req]
prompt = no
distinguished_name = subject
x509_extensions = extensions
[subject]
CN = Katchik Local Code Signing
[extensions]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
CERT
    /usr/bin/openssl req -new -x509 -newkey rsa:3072 -nodes -days 3650 -config "$work/certificate.conf" \
        -keyout "$work/key.pem" -out "$work/certificate.pem" 2>"$work/openssl.log" || {
            echo "La création de l’identité de Katchik a échoué." >&2; exit 1;
        }
    cat "$work/certificate.pem" "$work/key.pem" > "$combined"
    # A concurrent build can publish its complete identity first. Both must then use that same identity.
    ln "$combined" "$identity" 2>/dev/null || [[ -f "$identity" ]]
fi
/usr/bin/openssl x509 -in "$identity" -checkend 0 -noout >/dev/null
fingerprint=$(/usr/bin/openssl x509 -in "$identity" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d :)
requirement="identifier \"fr.lumafr.declic\" and certificate leaf = H\"$fingerprint\""
csreq -r "=$requirement" -b "$work/requirement.bin"
"$work/$package/rcodesign" sign --pem-file "$identity" --timestamp-url none \
    --code-requirements-file "$work/requirement.bin" "$bundle"
codesign --verify --strict -R "=$requirement" "$bundle"
