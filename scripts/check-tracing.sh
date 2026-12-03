#!/usr/bin/env bash
# BugKitTracing builds for an app extension on iOS, actors can call it, and text made while the app runs is refused by
# the compiler (stories 070, 073). Run from the repo root; needs the iOS SDK.
set -euo pipefail
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
compile=(xcrun --sdk iphoneos swiftc -swift-version 6 -application-extension -target arm64-apple-ios17.0 -sdk "$sdk"
  -I Sources/CBugKitTracing/include -Xcc "-fmodule-map-file=$out/module.modulemap")
printf 'module CBugKitTracing { header "%s" export * }\n' "$PWD/Sources/CBugKitTracing/include/CBugKitTracing.h" \
  >"$out/module.modulemap"
"${compile[@]}" -emit-module -module-name BugKitTracing -emit-module-path "$out/BugKitTracing.swiftmodule" \
  Sources/BugKitTracing/*.swift
# Callers that touch their own actor's state; data race errors need a full compile.
cp -f Tests/Adoption/TracingActorCallers.swift.fixture "$out/Callers.swift"
"${compile[@]}" -parse-as-library -c -I "$out" "$out/Callers.swift" -o "$out/Callers.o"
# The same code with a word from the source compiles, so the refusal below is about the text and nothing else.
sed 's/\.word(message)/.word("done")/' Tests/Adoption/TracingTextRefused.swift.fixture >"$out/Allowed.swift"
"${compile[@]}" -typecheck -I "$out" "$out/Allowed.swift"
cp -f Tests/Adoption/TracingTextRefused.swift.fixture "$out/Refused.swift"
if "${compile[@]}" -typecheck -I "$out" "$out/Refused.swift" 2>"$out/refused.txt"; then
  echo "text made while the app runs compiled into a trace" >&2
  exit 1
fi
grep -q "cannot convert value of type 'String' to expected argument type 'StaticString'" "$out/refused.txt" || {
  cat "$out/refused.txt" >&2
  exit 1
}
echo "BugKitTracing: builds for an extension; actors can call it; run-time text is refused"
