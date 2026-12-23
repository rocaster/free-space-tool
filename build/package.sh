#!/bin/bash
# Builds one ZIP per language: the .exe, the instructions and the script version.
# Usage: build/package.sh OUTPUT_FOLDER
set -e
root="$(cd "$(dirname "$0")/.." && pwd)"; out="$(realpath "$1")"; work="$(mktemp -d)"
for lang in en-US pt-BR; do
  cp -r "$root" "$work/$lang-src"
  dotnet build "$work/$lang-src/build/FreeSpaceTool.csproj" -c Release -p:Lang=$lang -o "$work/$lang-out" --nologo -v quiet
  dir="$work/$lang/FreeSpaceTool"; mkdir -p "$dir/script/src" "$dir/script/lang"
  cp "$work/$lang-out/FreeSpaceTool.exe" "$root/package/$lang/"*.txt "$dir/"
  cp "$root/FreeSpaceTool.ps1" "$root/package/$lang/"*.bat "$dir/script/"
  cp "$root/src/"* "$dir/script/src/"; cp "$root/lang/$lang.psd1" "$dir/script/lang/"
  (cd "$work/$lang" && rm -f "$out/FreeSpaceTool-1.0.0-$lang.zip" && zip -qr "$out/FreeSpaceTool-1.0.0-$lang.zip" FreeSpaceTool)
  sha256sum "$dir/FreeSpaceTool.exe" | sed "s#$work/##"
done
