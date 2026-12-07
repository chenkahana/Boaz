#!/usr/bin/env python3
"""Counts the cosmetic (element hiding) rules in the packaged blocking list: generic vs site-specific for given hosts,
and how many are expensive kinds (procedural, :has, attribute selectors, scriptlets)."""
import json, subprocess, sys
from pathlib import Path
app = Path(sys.argv[1]); hosts = sys.argv[2:]
found = subprocess.run(["find", str(app), "-name", "rules.txt"], capture_output=True, text=True).stdout.split()
out = {"rules_files": found}
if found:
    lines = Path(found[0]).read_text(errors="ignore").splitlines()
    out["total_lines"] = len(lines)
    cos = [l for l in lines if "##" in l and not l.startswith("!")]
    scr = [l for l in lines if "##+js(" in l]
    out["cosmetic_hide_rules"] = len(cos)
    out["scriptlet_rules"] = len(scr)
    generic = [l for l in cos if l.startswith("##")]
    out["generic_hide_rules"] = len(generic)
    def kind(l):
        s = l.split("##", 1)[1]
        return "procedural" if any(t in s for t in (":has(", ":xpath", ":-abp", ":matches-", ":upward", ":contains", ":style(")) else ("attribute" if "[" in s else "simple")
    out["generic_by_kind"] = {k: sum(1 for l in generic if kind(l) == k) for k in ("simple", "attribute", "procedural")}
    css = lambda ls: sum(len(l.split("##", 1)[1]) + len("{display:none!important}") + 1 for l in ls if "##+js(" not in l)
    out["generic_css_bytes_estimate"] = css(generic)
    res = subprocess.run(["find", str(app), "-name", "resources.json"], capture_output=True, text=True).stdout.split()
    if res: out["resources_json_bytes"] = Path(res[0]).stat().st_size
    for h in hosts:
        base = h.replace("www.", "")
        spec = [l for l in cos if not l.startswith("##") and any(base == d.lstrip("~") or base.endswith("." + d.lstrip("~")) for d in l.split("##", 1)[0].split(","))]
        out[h] = {"site_specific_hide_rules": len(spec), "site_scriptlets": sum("##+js(" in l for l in spec),
                  "by_kind": {k: sum(1 for l in spec if "##+js(" not in l and kind(l) == k) for k in ("simple", "attribute", "procedural")}}
print(json.dumps(out, indent=1))
