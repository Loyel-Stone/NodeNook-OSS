#!/bin/zsh
set -euo pipefail
task_root="${0:A:h:h}"
task_action="${1:-build}"
if (( $# > 0 )); then shift; fi
mkdir -p "$task_root/.build/ModuleCache"
export CLANG_MODULE_CACHE_PATH="$task_root/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$task_root/.build/ModuleCache"
task_swift="$(/usr/bin/xcrun --find swift)"
task_extra=()
# Swift 6.4's swiftbuild can miss the CLT Testing macro plugin on filtered rebuilds.
# Use the plugin already shipped with the selected toolchain; never download one.
task_testing_plugin="${task_swift:h:h}/lib/swift/host/plugins/testing/libTestingMacros.dylib"
if [[ "$task_action" == test && -f "$task_testing_plugin" ]]; then
  task_extra=(-Xswiftc -load-plugin-library -Xswiftc "$task_testing_plugin")
fi
exec "$task_swift" "$task_action" \
  --package-path "$task_root" \
  --scratch-path "$task_root/.build" \
  --cache-path "$task_root/.build/cache" \
  --config-path "$task_root/.build/config" \
  --security-path "$task_root/.build/security" \
  --manifest-cache local --disable-sandbox "${task_extra[@]}" "$@"
