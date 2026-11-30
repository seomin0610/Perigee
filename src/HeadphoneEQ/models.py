import json, re, sys, urllib.parse

# AutoEq results/INDEX.md -> one measurement per model: [name, form, measured by, path under results/]
rank = {"oratory1990": 0, "crinacle": 1}
best = {}
for line in open(sys.argv[1], encoding="utf-8"):
    m = re.match(r"- \[(.+)\]\(\./(.+)\) by (.+?)(?: on .+)?$", line.rstrip("\n"))
    if not m:
        continue
    name, path, by = m.group(1), urllib.parse.unquote(m.group(2)), m.group(3)
    parts = path.split("/")
    form = next((f for f in ("in-ear", "over-ear", "earbud") if len(parts) == 3 and parts[1].endswith(f)), None)
    if not form:
        continue
    key = " ".join(name.lower().split())
    old = best.get(key)
    if not old or rank.get(by, 2) < rank.get(old[2], 2):
        best[key] = [name, form, by, path]

models = sorted(best.values(), key=lambda m: m[0].lower())
if len(models) < 1000:
    sys.exit(f"only {len(models)} models, INDEX.md format changed?")
json.dump(models, open(sys.argv[2], "w", encoding="utf-8"), ensure_ascii=False, separators=(",", ":"))
print(f"{len(models)} models", file=sys.stderr)
