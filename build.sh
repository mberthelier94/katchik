#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
target_dir="$HOME/Applications"
if (( $# > 0 )); then target_dir="$1"; fi
cache="$HOME/Library/Caches/fr.lumafr.declic"
mkdir -p "$cache" "$target_dir"
scratch="$cache/swiftpm"
swift build -c release --scratch-path "$scratch"
bin_dir="$(swift build -c release --scratch-path "$scratch" --show-bin-path)"
stage="$(mktemp -d "$cache/bundle.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

bundle="$stage/Katchik.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
install -m 755 "$bin_dir/Katchik" "$bundle/Contents/MacOS/Katchik"
strip -x "$bundle/Contents/MacOS/Katchik"
install -m 644 Resources/Info.plist "$bundle/Contents/Info.plist"
plutil -lint "$bundle/Contents/Info.plist"
if [[ ! -f "$cache/Katchik.icns" || Resources/MakeIcon.swift -nt "$cache/Katchik.icns" || Resources/Katchik.png -nt "$cache/Katchik.icns" ]]; then
    mkdir "$stage/Katchik.iconset"
    xcrun swift Resources/MakeIcon.swift Resources/Katchik.png "$stage/Katchik.iconset"
    iconutil -c icns "$stage/Katchik.iconset" -o "$stage/Katchik.icns"
    mv "$stage/Katchik.icns" "$cache/Katchik.icns"
fi
install -m 644 "$cache/Katchik.icns" "$bundle/Contents/Resources/Katchik.icns"
/bin/bash Scripts/sign-local.sh "$bundle" "$stage"

target="$target_dir/Katchik.app"
legacy="$target_dir/Déclic.app"
incoming=$(mktemp -d "$target_dir/.katchik-install.XXXXXX")
trap 'rm -rf "$stage" "$incoming"' EXIT
ditto "$bundle" "$incoming/Katchik.app"
codesign --verify --strict "$incoming/Katchik.app"

bundle_id() { /usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null; }
verify_predecessor() {
    local installed=$1 requirement version
    if [[ -L "$installed" || "$(bundle_id "$installed" || true)" != "fr.lumafr.declic" ]]; then
        echo "Une autre application occupe déjà $installed." >&2; return 1
    fi
    codesign --verify --strict "$installed"
    requirement=$(codesign -d -r- "$installed" 2>/dev/null)
    if [[ "$requirement" == "designated => "* ]]; then
        codesign --verify --strict -R "=${requirement#designated => }" "$bundle" || {
            echo "Katchik doit conserver la signature de la copie installée." >&2; return 1;
        }
    else
        version=$(plutil -extract CFBundleShortVersionString raw "$installed/Contents/Info.plist")
        if [[ "$requirement" != "# designated => cdhash "* || ! "$version" =~ ^0\.[123]\. ]]; then
            echo "Impossible de vérifier l’identité de $installed." >&2; return 1
        fi
    fi
}

# An unrelated app that happens to be named Déclic is independent of this migration.
old_path=""
if [[ -d "$legacy" && ! -L "$legacy" && "$(bundle_id "$legacy" || true)" == "fr.lumafr.declic" ]]; then
    verify_predecessor "$legacy"
    old_path="$legacy"
fi
mode=create
if [[ -e "$target" || -L "$target" ]]; then
    verify_predecessor "$target"
    mode=replace
elif [[ -n "$old_path" ]]; then
    mode=rename
fi

# An exclusive rename and an atomic exchange keep a complete app at the target, even on a retry.
swift - "$incoming/Katchik.app" "$target" "$mode" "$old_path" "$incoming/previous.app" <<'SWIFT'
import Darwin
let args = CommandLine.arguments
let (incoming, target, mode, old) = (args[1], args[2], args[3], args[4])
func moveExclusively(_ source: String, _ destination: String) {
    guard renamex_np(source, destination, UInt32(RENAME_EXCL)) == 0 else { perror("Renommage de Katchik"); exit(1) }
}
if mode == "rename" { moveExclusively(old, target) }
let flags = mode == "create" ? RENAME_EXCL : RENAME_SWAP
if renamex_np(incoming, target, UInt32(flags)) != 0 {
    perror("Installation de Katchik")
    if mode == "rename" { moveExclusively(target, old) }
    exit(1)
}
if mode == "replace", !old.isEmpty { moveExclusively(old, args[5]) }
SWIFT
codesign --verify --strict "$target"
echo "$target"
