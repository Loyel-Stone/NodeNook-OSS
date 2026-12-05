#!/bin/zsh
set -euo pipefail
# Local public candidate only: never queries or uses a personal signing identity.
task_config=debug
if (( $# == 1 )) && [[ "$1" == --release ]]; then
  task_config=release
elif (( $# != 0 )); then
  print -u2 'Usage: scripts/build-app.sh [--release] (local ad-hoc signing only)'
  exit 2
fi
task_root="${0:A:h:h}"
task_app="$task_root/build/NodeNook Public.app"
"$task_root/scripts/swift.sh" build -c "$task_config" --only-use-versions-from-resolved-file --product NodeNook
"$task_root/scripts/swift.sh" build -c "$task_config" --only-use-versions-from-resolved-file --product NodeNookAskpass
task_bin="$("$task_root/scripts/swift.sh" build -c "$task_config" --show-bin-path)"
mkdir -p "$task_app/Contents/MacOS" "$task_app/Contents/Resources"
cp "$task_bin/NodeNook" "$task_app/Contents/MacOS/NodeNook"
cp "$task_bin/NodeNookAskpass" "$task_app/Contents/MacOS/NodeNookAskpass"
# SwiftPM localization resources must travel with the executable.
for task_bundle in "$task_bin"/NodeNook_*.bundle(N); do
  cp -R "$task_bundle" "$task_app/Contents/Resources/"
done
cp "$task_root/Support/Info.plist" "$task_app/Contents/Info.plist"
cp "$task_root/Assets/AppIcon/NodeNook.icns" "$task_app/Contents/Resources/NodeNook.icns"
cp "$task_root/docs/SWIFTTERM-LICENSE.txt" "$task_app/Contents/Resources/SWIFTTERM-LICENSE.txt"
cp "$task_root/LICENSE" "$task_app/Contents/Resources/LICENSE.txt"
cp "$task_root/DISCLAIMER.md" "$task_app/Contents/Resources/DISCLAIMER.md"
/usr/bin/codesign --force --sign - --identifier org.nodenook.public.Askpass "$task_app/Contents/MacOS/NodeNookAskpass"
/usr/bin/shasum -a 256 "$task_app/Contents/MacOS/NodeNookAskpass" | /usr/bin/cut -d ' ' -f 1 > "$task_app/Contents/Resources/public-helper.sha256"
/usr/bin/codesign --force --sign - "$task_app"
/usr/bin/codesign --verify --deep --strict "$task_app"
print "本地公开候选已生成：$task_app"
print "运行：open '$task_app'"
