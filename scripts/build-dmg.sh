#!/bin/zsh
set -euo pipefail

task_root="${0:A:h:h}"
if (( $# != 0 )) || [[ "$(/usr/bin/uname -m)" != arm64 ]]; then
  print -u2 'Run scripts/build-dmg.sh without arguments on Apple silicon.'
  exit 2
fi
task_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$task_root/Support/Info.plist")"
task_image="$task_root/build/NodeNook-$task_version-arm64.dmg"
[[ ! -e "$task_image" ]] || { print -u2 'The disk image already exists.'; exit 1; }
"$task_root/scripts/build-app.sh" --release
task_app="$task_root/build/NodeNook Public.app"
[[ "$(/usr/bin/lipo -archs "$task_app/Contents/MacOS/NodeNook")" == arm64 ]]
[[ "$(/usr/bin/lipo -archs "$task_app/Contents/MacOS/NodeNookAskpass")" == arm64 ]]

task_staging="$(/usr/bin/mktemp -d)"
trap '/bin/rm -rf -- "$task_staging"' EXIT
/usr/bin/ditto "$task_app" "$task_staging/NodeNook.app"
/bin/ln -s /Applications "$task_staging/Applications"
/usr/bin/hdiutil create -quiet -volname NodeNook -srcfolder "$task_staging" -format UDZO "$task_image"
/usr/bin/hdiutil verify "$task_image"
(cd "$task_root/build" && /usr/bin/shasum -a 256 "${task_image:t}" > "${task_image:t}.sha256")
print "Local review image (ad-hoc App, not notarized): $task_image"
