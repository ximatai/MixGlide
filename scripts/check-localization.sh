#!/bin/zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
if (( $# == 0 )); then
  bundle=build/local.noindex/MixGlide.app
  mode=beta
elif (( $# == 2 )) && [[ "$1" == --resources-only ]]; then
  bundle="$2"
  mode=resources
else
  printf 'Usage: %s [--resources-only /path/to/MixGlide.app]\n' "$0" >&2
  exit 2
fi
python3 -I - "$bundle" "$mode" <<'PY'
import json,re,subprocess,pathlib,plistlib,sys
contents=pathlib.Path(sys.argv[1])/'Contents'
root=pathlib.Path.cwd(); catalog=json.loads((root/'Resources/Localizable.xcstrings').read_text())['strings']
used=set()
for file in (root/'Sources').glob('*.swift'):
    for match in re.finditer(r'L10n\.text\(("(?:[^"\\]|\\.)*")',file.read_text()):used.add(json.loads(match[1]))
assert used==set(catalog),('catalog mismatch',used-set(catalog),set(catalog)-used)
info=json.loads((root/'Resources/InfoPlist.xcstrings').read_text())['strings']
bundle=plistlib.loads((root/'Info.plist').read_bytes())
for table,entries in [('Localizable',catalog),('InfoPlist',info)]:
    # L10n.text keys are managed here, not discovered by Xcode extraction.
    for key,item in entries.items():
        assert item.get('extractionState')=='manual',(table,key,'check Xcode sync')
    for lang in ('en','zh-Hans'):
        path=contents/'Resources'/f'{lang}.lproj'/f'{table}.strings'
        compiled=plistlib.loads(subprocess.check_output(['plutil','-convert','xml1','-o','-',str(path)]))
        for key,item in entries.items():
            unit=item['localizations'][lang]['stringUnit']
            assert unit['state']=='translated' and unit['value'].strip(),(lang,key)
            assert compiled.get(key)==unit['value'],(table,lang,key,'compiled translation mismatch')
            if table=='InfoPlist' and (lang=='en' or key in ('CFBundleName','CFBundleDisplayName')):
                assert unit['value']==bundle[key],(lang,key,'bundle mismatch')
    for key,item in entries.items():
        en,zh=[item['localizations'][lang]['stringUnit']['value'] for lang in ('en','zh-Hans')]
        signature=lambda s: sorted(re.findall(r'%(?:\d+\$)?(?:lld|ld|d|@)',s))
        assert signature(en)==signature(zh),key
if sys.argv[2]=='resources':
    print(f'PASS: {len(used)} keys; compiled EN/ZH resources, permission text and format arguments')
    sys.exit(0)
# A normal app ignores this beta-only flag and would start the menu-bar UI.
binary=contents/'MacOS/MixGlide'
if b'--localization-check' not in binary.read_bytes():
    sys.exit('FAIL: missing --localization-check. Build the local beta or use --resources-only.')
for lang,expected in [('en','en'),('zh-Hans','zh-Hans'),('ja','en')]:
    r=json.loads(subprocess.check_output([binary,'--localization-check','-AppleLanguages',f'({lang})'],text=True))
    assert r['menu']==catalog['Follow System']['localizations'][expected]['stringUnit']['value'],(lang,r)
    assert 'TestApp' in r['voiceover'] and '%@' not in r['voiceover'],r
    assert r['permission']==info['NSAudioCaptureUsageDescription']['localizations'][expected]['stringUnit']['value'],r
    assert '-6' in r['error'] and '%2$' not in r['error'],r
    print(lang, json.dumps(r,ensure_ascii=False))
r=json.loads(subprocess.check_output([binary,'--localization-check','-AppleLanguages','(en)','-AppleLocale','fr_FR'],text=True))
assert r['percentage'] in ['37\u00a0%','37\u202f%'],repr(r['percentage'])
print(f'PASS: {len(used)} keys; final app EN/ZH resources, unsupported-language fallback, permission/error/AX substitution, French percent spacing')
PY
scratch="$(mktemp -d "${TMPDIR:-/tmp}/mixglide-l10n.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
python3 - "$scratch" <<'PY'
import pathlib,json,sys
out=pathlib.Path(sys.argv[1]); res=out/'Pseudo.app/Contents/Resources';res.mkdir(parents=True)
for p in pathlib.Path('Resources').glob('*.xcstrings'):
    c=json.loads(p.read_text())
    for item in c['strings'].values():
        unit=item['localizations']['en']['stringUnit']
        unit['value']='⟦Extended localized text — '+unit['value']+' — extended⟧'
    (out/p.name).write_text(json.dumps(c,ensure_ascii=False))
PY
mkdir -p "$scratch/Pseudo.app/Contents/MacOS"
xcrun swiftc -swift-version 6 -parse-as-library -target arm64-apple-macosx26.0 Sources/Localization.swift Tools/LocalizationProbe.swift -o "$scratch/Pseudo.app/Contents/MacOS/Probe"
cp Info.plist "$scratch/Pseudo.app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleExecutable Probe' "$scratch/Pseudo.app/Contents/Info.plist"
for catalog in "$scratch"/*.xcstrings; do
  xcrun xcstringstool compile "$catalog" --language en --output-directory "$scratch/Pseudo.app/Contents/Resources"
done
"$scratch/Pseudo.app/Contents/MacOS/Probe" -AppleLanguages '(en)' > "$scratch/result.txt"
python3 -I - "$scratch/result.txt" <<'PY'
import pathlib,sys
lines=pathlib.Path(sys.argv[1]).read_text().splitlines()
assert len(lines)==3 and all('Extended localized text' in s for s in lines)
assert len(lines[0])>len('Follow System')*2
assert 'Example App' in lines[1] and '%@' not in lines[1]
assert 'deliberately long output device' in lines[2] and '%@' not in lines[2]
print('PASS: compiled extended pseudo-localization and formatted long names (not a GUI fit test)')
PY
