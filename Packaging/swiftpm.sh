#!/bin/bash
set -euo pipefail

workspace="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
cd "$workspace"

build_dir="$workspace/.build"
mkdir -p "$build_dir/tmp" "$build_dir/shared-cache" "$build_dir/ModuleCache"
export TMPDIR="$build_dir/tmp/"
export CLANG_MODULE_CACHE_PATH="$build_dir/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$build_dir/ModuleCache"

case "${1:-}" in
    build|test|run)
        action="$1"
        shift
        exec swift "$action" --scratch-path "$build_dir" --cache-path "$build_dir/shared-cache" "$@"
        ;;
    script)
        shift
        exec swift "$@"
        ;;
    *)
        printf '%s\n' 'Usage: swiftpm.sh {build|test|run|script} [arguments]' >&2
        exit 2
        ;;
esac
