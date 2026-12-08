#!/usr/bin/env bash
# 生成 Windows 版的对照资料：中英文参考截图与文案导出。只在本机使用，不进仓库。
#
# 用法：scripts/export-windows-reference.sh [输出目录]
#       默认输出到交接文件夹 ../../windows-workspace/handoff/reference（Windows 版开发对话从那里读取）
# 产物：<输出目录>/zh-Hans/*.png、en/*.png（截图测试的输出，两种语言文件名一一对应）
#       <输出目录>/strings/strings.json、strings.csv（三个 .xcstrings 的中英文对照与格式占位符）
#
# 英文那一遍有几个测试直接断言中文文案，必然失败，属预期；截图照常生成。
set -uo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
out_dir="${1:-$(cd -- "$project_dir/../.." && pwd)/windows-workspace/handoff/reference}"
snapshots="$HOME/Library/Containers/com.deadliner.macos.testhost/Data/tmp/deadliner-snapshots"
cd "$project_dir"
unset DEADLINER_CORE_DIR DEADLINER_LIFI_MODE DEADLINER_CORE_SOURCE
xcodegen generate --quiet

suites=(TaskListSnapshotTests StatsShareTests CaptureTests FocusTimerTests DatePickerTests OverviewTests ParityFeaturesTests)
only=()
for suite in "${suites[@]}"; do only+=("-only-testing:DeadlinerMacTests/$suite"); done

for spec in "zh-Hans CN" "en US"; do
  set -- $spec
  rm -rf "$snapshots"
  xcodebuild -project DeadlinerMac.xcodeproj -scheme DeadlinerMac -destination 'platform=macOS' \
    -derivedDataPath "$HOME/Library/Caches/DeadlinerMacBuild/DebugDerivedData" \
    test -testLanguage "$1" -testRegion "$2" "${only[@]}" 2>&1 | grep -E "Executed [0-9]+ tests" | tail -1
  if [[ ! -d "$snapshots" ]]; then
    echo "error: no snapshots for $1" >&2
    exit 1
  fi
  rm -rf "${out_dir:?}/$1"
  mkdir -p "$out_dir"
  cp -R "$snapshots" "$out_dir/$1"
  echo "$1: $(ls "$out_dir/$1" | wc -l | tr -d ' ') files"
done

python3 - "$out_dir/strings" <<'EOF'
import csv, json, pathlib, re, sys
out = pathlib.Path(sys.argv[1]); out.mkdir(parents=True, exist_ok=True)
def value(entry, lang):
    return entry.get('localizations', {}).get(lang, {}).get('stringUnit', {}).get('value')
rows = []
for name in ['Localizable', 'InfoPlist', 'AppShortcuts']:
    catalog = json.load(open(f'Resources/{name}.xcstrings'))
    for key, entry in catalog['strings'].items():
        if not key:
            continue
        zh = value(entry, 'zh-Hans') or key
        rows.append({'file': name, 'key': key, 'zh-Hans': zh, 'en': value(entry, 'en'),
                     'comment': entry.get('comment', ''),
                     'formatSpecifiers': re.findall(r'%(?:\d+\$)?(?:lld|ld|d|@|f|\.\d+f|%)|\$\{\w+\}', zh)})
json.dump(rows, open(out / 'strings.json', 'w'), ensure_ascii=False, indent=2)
with open(out / 'strings.csv', 'w', newline='') as f:
    writer = csv.DictWriter(f, fieldnames=['file', 'key', 'zh-Hans', 'en', 'comment', 'formatSpecifiers'])
    writer.writeheader()
    for row in rows:
        writer.writerow({**row, 'formatSpecifiers': ' '.join(row['formatSpecifiers'])})
print(f"strings: {len(rows)} ({sum(1 for r in rows if not r['en'])} without English)")
EOF
