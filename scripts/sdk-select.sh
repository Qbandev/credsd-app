#!/usr/bin/env bash
# Shared SDK / XCTest detection for the local build and render scripts. On a Mac with ONLY the
# Command Line Tools (no Xcode), a recent macOS SDK ships a SwiftUI where `@State` (and friends) is a
# Swift MACRO, and expanding that macro needs the SwiftUIMacros plugin that is bundled with Xcode,
# not with the Command Line Tools. Building the app target then fails with dozens of "external macro
# implementation type 'SwiftUIMacros.StateMacro' could not be found". XCTest is likewise an Xcode
# component, so `swift test` cannot run under CLT-only.
#
# The default SDK path (…/SDKs/MacOSX.sdk) is a SYMLINK that moves to the newest installed SDK, so it
# cannot be trusted by name. We pick the SDK by PROBING: compile a tiny `@State` SwiftUI file against
# each candidate SDK and choose the newest one that actually compiles with the current toolchain.
#
# This file is meant to be sourced, not executed. It defines:
#   resolve_build_sdkroot    -> prints the resolved SDKROOT to export (a real, symlink-free path), or
#                               returns 1 with guidance when no installed SDK builds SwiftUI here.
#   ensure_build_matches_sdk -> drops stale SwiftPM products when the chosen SDK differs from the one
#                               the previous build used, so the next build really uses the picked SDK.
#   xctest_available         -> returns 0 when `swift test` can run here, 1 otherwise.
# All print their reasoning to stderr so the caller can "report what it chose".

# True when the active developer dir is the Command Line Tools, not a full Xcode.
_clt_only() {
    local dev
    dev="$(xcode-select -p 2>/dev/null || true)"
    case "$dev" in
        *CommandLineTools*) return 0 ;;
        *) return 1 ;;
    esac
}

# Resolves a path to its real, symlink-free location. SDKs are directories, so `cd … && pwd -P`
# resolves every symlink in the chain (…/MacOSX.sdk -> …/MacOSX27.2.sdk) portably on macOS, where
# `readlink -f` is not always present.
_resolve_path() {
    local p="$1"
    [ -n "$p" ] || return 1
    if [ -d "$p" ]; then
        (cd "$p" 2>/dev/null && pwd -P)
    else
        local dir base
        dir="$(dirname "$p")"; base="$(basename "$p")"
        (cd "$dir" 2>/dev/null && printf '%s/%s\n' "$(pwd -P)" "$base")
    fi
}

# Prints the candidate macOS SDKs, newest version first, as real (symlink-free) paths with no
# duplicates: the toolchain default (resolved) plus every Command Line Tools SDK.
_candidate_sdks() {
    local raw=() real seen=" " sdk
    local default_sdk clt_dir
    default_sdk="$(xcrun --show-sdk-path 2>/dev/null || true)"
    # Overridable only so the shell logic can be exercised off a Mac; defaults to the real location.
    clt_dir="${CREDSDAPP_CLT_SDK_DIR:-/Library/Developer/CommandLineTools/SDKs}"
    for sdk in "$default_sdk" "$clt_dir"/MacOSX*.sdk; do
        [ -n "$sdk" ] || continue
        [ -d "$sdk" ] || continue
        real="$(_resolve_path "$sdk")"
        [ -n "$real" ] || continue
        [ -d "$real" ] || continue
        case "$seen" in *" $real "*) continue ;; esac
        seen="$seen$real "
        raw+=("$real")
    done
    [ "${#raw[@]}" -gt 0 ] || return 0
    # Version sort on the real paths (…/MacOSX27.2.sdk) so the newest comes first.
    printf '%s\n' "${raw[@]}" | sort -rV
}

# True when a 3-line `@State` SwiftUI file compiles against this SDK with the current toolchain. This
# is the authoritative test: under CLT-only it fails for an SDK whose SwiftUI needs the Xcode macro
# plugin, and passes for one that does not — without us having to parse `.swiftinterface` per arch.
_sdk_can_build_swiftui() {
    local sdk="$1" probe out rc
    probe="$(mktemp -t credsdapp-sdkprobe.XXXXXX)" || return 1
    mv "$probe" "$probe.swift" 2>/dev/null || true
    probe="$probe.swift"
    cat > "$probe" <<'SWIFT'
import SwiftUI
@available(macOS 14, *)
struct _CredsdAppSDKProbe: View {
    @State private var value = 0
    var body: some View { Text("\(value)") }
}
SWIFT
    # Typecheck only (no codegen) for speed. Target arm64 macOS 14, the app's minimum.
    out="$(xcrun swiftc -sdk "$sdk" -target arm64-apple-macos14 -typecheck "$probe" 2>&1)"
    rc=$?
    rm -f "$probe"
    if [ $rc -ne 0 ]; then
        # Surface the first line so a reader can see why an SDK was rejected.
        printf '%s\n' "$out" | head -n1 >&2
        return 1
    fi
    return 0
}

# Prints the resolved SDKROOT to export (a real, symlink-free SDK path), or returns 1 with guidance
# when no installed SDK builds SwiftUI with this toolchain. Always prints an explicit path (never
# empty), so the caller pins a stable SDK instead of relying on the moving MacOSX.sdk symlink.
resolve_build_sdkroot() {
    if ! _clt_only; then
        echo "==> Toolchain: full Xcode detected (SwiftUI macro plugin present)." >&2
    else
        echo "==> Toolchain: Command Line Tools only (no Xcode); probing SDKs for a buildable SwiftUI." >&2
    fi

    local default_real
    default_real="$(_resolve_path "$(xcrun --show-sdk-path 2>/dev/null || true)")"

    local chosen="" sdk
    while IFS= read -r sdk; do
        [ -n "$sdk" ] || continue
        if _sdk_can_build_swiftui "$sdk"; then
            chosen="$sdk"
            break
        fi
        echo "==> SDK rejected (SwiftUI does not compile here): $sdk" >&2
    done < <(_candidate_sdks)

    if [ -n "$chosen" ]; then
        if [ "$chosen" = "$default_real" ]; then
            echo "==> SDK: the default SDK builds SwiftUI here; pinning it: $chosen" >&2
        else
            echo "==> SDK: the default SDK's SwiftUI does not compile here; pinning $chosen instead." >&2
        fi
        printf '%s\n' "$chosen"
        return 0
    fi

    echo "FAIL: no installed macOS SDK builds a SwiftUI @State view with this toolchain. On a" >&2
    echo "      Command-Line-Tools-only Mac, install Xcode (then 'sudo xcode-select -s" >&2
    echo "      /Applications/Xcode.app'), or install a Command Line Tools SDK whose SwiftUI does not" >&2
    echo "      need the Xcode macro plugin, and retry." >&2
    return 1
}

# Drops stale SwiftPM products when the chosen SDK differs from the one the previous build used, so
# the next `swift build` really recompiles against the SDK we picked. SwiftPM may otherwise reuse a
# cached build from another SDK, hiding a wrong SDK choice (the symptom: the SDK line prints but the
# screens come from the old binary). Call it after SDKROOT is exported, before `swift build`.
ensure_build_matches_sdk() {
    local build_dir="${1:-.build}"
    local stamp="$build_dir/.credsdapp-sdkroot"
    local current="${SDKROOT:-default}"
    if [ -f "$stamp" ] && [ "$(cat "$stamp" 2>/dev/null)" != "$current" ]; then
        echo "==> SDK changed since the last build; removing $build_dir so the picked SDK is used." >&2
        rm -rf "$build_dir"
    fi
    mkdir -p "$build_dir"
    printf '%s\n' "$current" > "$stamp"
}

# True when `swift test` can run (XCTest is an Xcode component, absent under CLT-only).
xctest_available() {
    if ! _clt_only; then return 0; fi
    xcrun --find xctest >/dev/null 2>&1
}

# True when this file is being SOURCED (not executed), in both bash and zsh.
_sdk_select_sourced() {
    # zsh: the eval context names a 'file' segment when the current script is sourced.
    if [ -n "${ZSH_VERSION:-}" ]; then
        case "${ZSH_EVAL_CONTEXT:-}" in
            *file*) return 0 ;;
            *) return 1 ;;
        esac
    fi
    # bash: BASH_SOURCE[0] is this file; it differs from $0 only when sourced.
    if [ -n "${BASH_SOURCE:-}" ]; then
        [ "${BASH_SOURCE[0]}" != "$0" ]
        return
    fi
    # Other POSIX shells: this file is documented as source-only, so assume sourced.
    return 0
}

# When this file is SOURCED directly in an interactive shell (bash or zsh) — `source
# scripts/sdk-select.sh` — export SDKROOT so a later `swift build --product CredsdAppApp` in that
# shell uses the resolved SDK. The install/render scripts set SDK_SELECT_SKIP_AUTO before sourcing to
# keep their own resolve-and-fail path and output unchanged. This block never calls `exit`, so a
# resolution failure leaves an interactive shell open with SDKROOT unset.
if [ -z "${SDK_SELECT_SKIP_AUTO:-}" ] && _sdk_select_sourced; then
    if _sdk_select_root="$(resolve_build_sdkroot)" && [ -n "$_sdk_select_root" ]; then
        export SDKROOT="$_sdk_select_root"
        echo "==> Exported SDKROOT=$SDKROOT" >&2
    fi
    unset _sdk_select_root
fi
