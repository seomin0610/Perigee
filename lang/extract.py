import pathlib, re

root = pathlib.Path(__file__).resolve().parent.parent
lit = r'@"((?:[^"\\\n]|\\.)*)"'
call = re.compile(r'\b[A-Z]{2,3}L\(\s*((?:' + lit + r'\s*)+)\)')
sky = re.compile(r'^\t\{ "((?:[^"\\]|\\.)*)", \d', re.M)

keys = {}
for f in sorted((root / 'src').rglob('*')):
    if f.suffix not in ('.m', '.h') or 'WatchLyrics' in f.parts:
        continue
    s = f.read_text(errors='ignore')
    for m in call.finditer(s):
        keys.setdefault(''.join(re.findall(lit, m.group(1))))
    if f.name == 'RLSky.h':
        for m in sky.finditer(s):
            keys.setdefault(m.group(1))

(root / 'lang' / 'en.strings').write_text(''.join(f'"{k}" = "{k}";\n' for k in keys))
print(len(keys))
