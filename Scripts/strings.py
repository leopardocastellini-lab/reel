#!/usr/bin/env python3
"""Lists visible English text in the app and checks it against the Italian catalogue.

strings.py          reports text without an Italian translation (exit 1 if any)
strings.py --list   prints every key found
"""
import json, pathlib, re, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
LITERAL = r'"((?:[^"\\]|\\\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)|\\.)*)"'
CALLS = r'(?:Text|Label|Button|Toggle|Picker|Section|Stepper|TextField|SecureField|LabeledContent|Menu|NavigationLink|Link|ContentUnavailableView|Shelf|LocalizedStringKey|posters|section|row|link|fact|value|line|way|notice|choice|picker|LibraryGrid\(title:|navigationTitle|accessibilityLabel|accessibilityHint|confirmationDialog|LocalizedStringResource|IntentDescription)\(\s*(?:\.\w+,\s*)?'
PATTERNS = [CALLS + LITERAL, r'String\(localized:\s*' + LITERAL, r'(?:title|description|hint|problem|prompt|shortTitle|detail)\s*[:=]\s*(?:Text\()?' + LITERAL, r'\?\s*' + LITERAL + r'\s*:\s*' + LITERAL, r'\?\s*"[^"]*"\s*:\s*' + LITERAL, r'(?:case [^:\n]+|default):\s*(?:problem = )?' + LITERAL, r'way\([^,]+,\s*"[^"]*",\s*' + LITERAL, r'(?:accessibilityLabel|navigationTitle)\([^"\n]*\?\s*' + LITERAL]
INTEGERS = re.compile(r'(count|seconds|season|episode|Number|Int\(|\$0\)?$|^season|currentSeason)')
IGNORED = re.compile(r'^(https?://|correct|replace|preferred|en-US|it-IT|code\.videolan|[\w.\-]+\.(fill|circle|slash)|[a-z0-9.\-]+|Reel|[A-Z]{2,5}|—|\W*)$')


def key(raw):
    """Swift interpolations become the placeholders used in string catalogues."""
    out, i = '', 0
    while i < len(raw):
        if raw.startswith('\\(', i):
            depth, j = 1, i + 2
            while depth: depth += {'(': 1, ')': -1}.get(raw[j], 0); j += 1
            inner = raw[i + 2:j - 1]
            text = '.count' not in inner and re.search(r'Format\.|formatted|name|title|Title|query|host|username|playLabel', inner)
            out += '%@' if text or inner in ('$0',) and 'Season' not in raw and 'seconds' not in raw and 'Episode' not in raw else '%lld'
            i = j
        else: out += raw[i]; i += 1
    return out.replace('\\n', '\n').replace('\\"', '"')


def found():
    keys = set()
    for folder in ('App', 'ShareExtension'):
        for path in sorted((ROOT / folder).rglob('*.swift')):
            source = re.sub(r'Text\(verbatim:.*', '', path.read_text(encoding='utf-8'))
            for pattern in PATTERNS:
                for match in re.finditer(pattern, source):
                    for raw in match.groups():
                        if raw and re.search(r'[A-Za-z]', re.sub(r'%(lld|@)', '', key(raw))) and not IGNORED.match(raw) and not re.match(r'^(correct|replace)\\\(|^preferred|^code\.videolan', raw): keys.add(key(raw))
    return keys


if __name__ == '__main__':
    keys = found()
    if '--list' in sys.argv: print('\n'.join(sorted(keys))); sys.exit()
    catalogue = json.loads((ROOT / 'App/Resources/Localizable.xcstrings').read_text(encoding='utf-8'))['strings']
    missing = sorted(k for k in keys if 'it' not in catalogue.get(k, {}).get('localizations', {}))
    print('\n'.join('missing: ' + k for k in missing) or f'All {len(keys)} strings are translated')
    sys.exit(bool(missing))
