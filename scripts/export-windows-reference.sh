#!/usr/bin/env bash
# 中英文截图和文案只在本机使用。输出到新目录，保留已经对照过的参考版本。
# 用法：scripts/export-windows-reference.sh [新目录 [中文测试日志 英文测试日志]]
# 传入日志时，同目录必须有 <日志名去掉.log>-snapshots/ 及 manifest.json。
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
out_dir="${1:-$(cd -- "$project_dir/../.." && pwd)/windows-workspace/handoff/reference-$(date +%Y%m%d-%H%M%S)}"
if [[ $# != 0 && $# != 1 && $# != 3 ]]; then echo "Expected a new output directory and optionally two test logs" >&2; exit 64; fi
if [[ -e "$out_dir" || -L "$out_dir" ]]; then echo "Refusing to overwrite: $out_dir" >&2; exit 1; fi
mkdir -p "$(dirname "$out_dir")"
out_dir="$(cd -- "$(dirname "$out_dir")" && pwd)/$(basename "$out_dir")"
stage="$(mktemp -d "$out_dir.staging.XXXXXX")"
trap 'if [[ -d "$stage" ]]; then echo "Incomplete export retained in $stage" >&2; fi' EXIT
if [[ $# == 3 ]]; then
  for language in zh-Hans en; do
    if [[ "$language" == zh-Hans ]]; then log="$2"; else log="$3"; fi
    python3 "$project_dir/scripts/reference_snapshots.py" "$log" "${log%.log}-snapshots" "$stage/$language" "$language" saved
  done
else
  cd "$project_dir"
  unset DEADLINER_CORE_DIR DEADLINER_LIFI_MODE DEADLINER_CORE_SOURCE
  scripts/build-core.sh debug
  xcodegen generate --quiet
  snapshots="$HOME/Library/Containers/com.deadliner.macos.testhost/Data/tmp/deadliner-snapshots"
  mkdir -p "$project_dir/build"
  results="$(mktemp -d "$project_dir/build/reference.XXXXXX")"
  echo "XCTest logs: $results"
  for language in zh-Hans en; do
    if [[ "$language" == zh-Hans ]]; then region=CN; else region=US; fi
    log="$results/$language.log"
    xcodebuild -project DeadlinerMac.xcodeproj -scheme DeadlinerMac -destination 'platform=macOS,arch=arm64' \
      -derivedDataPath "$HOME/Library/Caches/DeadlinerMacBuild/DebugDerivedData" -parallel-testing-enabled NO \
      test -testLanguage "$language" -testRegion "$region" >"$log" 2>&1 || { tail -30 "$log" >&2; exit 1; }
    python3 scripts/reference_snapshots.py "$log" "$snapshots" "$stage/$language" "$language" live
  done
fi
cd "$project_dir"
python3 - "$stage/strings" <<'EOF'
import csv, json, pathlib, re, sys
out = pathlib.Path(sys.argv[1])
zh, en = [{f.name for f in (out.parent / lang).glob("*.png")} for lang in ("zh-Hans", "en")]
sheets = {"task-detail", "categories", "onboarding", "profile", "daily-brief", "lifi", "calendar", "calendar-denied"}
required = {f"sheet-{key}-{scheme}.png" for key in sheets for scheme in ("light", "dark")}
if zh != en or len(zh) < 142 or not required.issubset(zh):
    raise ValueError(f"Incomplete bilingual reference: {len(zh)} Chinese, {len(en)} English, differences {zh ^ en}")
out.mkdir()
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
if [[ -e "$out_dir" || -L "$out_dir" ]]; then echo "Destination appeared during export" >&2; exit 1; fi
mv "$stage" "$out_dir"
printf 'Exported %s\n' "$out_dir"
