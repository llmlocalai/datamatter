#!/usr/bin/env python3
"""
Check the figures typed into database/seed_*.json against the documents the
knowledge base holds.

These seeds are the only numbers on the site a person entered. Each row names its
document in `kb_file`, a path under the knowledge base with * for the download
date. This reads the document and looks for the figure, so a typing error or a
wrong citation shows here. It changes nothing. Exit 1 means something did not match.

    python3 scripts/check_seeds.py
"""
import datetime as dt, functools, glob, json, os, re, subprocess, sys
from etl_analytics import KB, REPO

OIG = "_raw/07-Financial-Statements-and-Audit-Reports/DoD-OIG-Financial-Statement-Audits/"
GAO = "_raw/12-Oversight/GAO-DoD-Financial-Management/FY2026/gao-26-109115.pdf"
NFR = {2018: "FY2018/noNum_Understanding*", 2019: "FY2019/noNum_Understanding*", 2020: "FY2020/noNum_Understanding*",
       2021: "FY2021/noNum_Understanding*", 2022: "FY2022/DODIG-2023-070*", 2023: "FY2023/DODIG-2024-114*",
       2024: "FY2024/DODIG-2025-074*", 2025: "FY2025/DODIG-2026-032*"}
SLOA = "_raw/02-DoD-Guidance/SFIS-DoD-Standard-COA/SLoA_Accounting_Class_Memo.pdf"
COUNTED = {"entities_disclaimed"}      # the auditor lists the entities and prints no total

seed = lambda name: json.load(open(os.path.join(REPO, "database", f"seed_{name}.json"), encoding="utf-8"))
squash = lambda s: re.sub(r"[^a-z0-9]", "", s.lower())
day = lambda iso: (lambda d: f"{d:%B} {d.day}, {d.year}")(dt.date.fromisoformat(iso))
bad, done = [], 0

@functools.lru_cache(None)
def text(pattern):
    hits = sorted(glob.glob(os.path.join(KB, pattern)))
    if not hits: return None
    out = subprocess.run(["pdftotext", hits[-1], "-"], capture_output=True, text=True).stdout
    return re.sub(r"\s+", " ", out)

def check(ok, what):
    global done
    done += 1
    if not ok: bad.append(what)

def has(t, n):
    return re.search(rf"(?<![\d,.]){re.escape(n)}(?![\d,])", t) is not None

def signed(t):
    m = re.findall(r"Approved ([A-Z][a-z]+ \d{1,2}, \d{4})", t)
    if m: return m[-1]
    m = re.search(r"\b([A-Z][a-z]{2})t?\. (\d{1,2}, \d{4})", t)      # the margin date at the head of the act
    return f"{dt.datetime.strptime(m[1], '%b'):%B} {m[2]}" if m else None

rows = seed("approp_calendar")["rows"]["dm_approp_event"]
acts = {r["fiscal_year"]: r["start_date"] for r in rows if r["event_kind"] == "enactment"}
for r in rows:
    what = f"calendar FY{r['fiscal_year']} {r['event_kind']} {r['public_law'] or ''}"
    t = text(r["kb_file"])
    if t is None: check(False, f"{what}: no file {r['kb_file']}"); continue
    if r["event_kind"] == "enactment":
        check(signed(t) == day(r["start_date"]), f"{what}: signed {signed(t)}, seed says {r['start_date']}")
    elif r["event_kind"] == "cr":
        fy = r["fiscal_year"]
        check(r["start_date"] == f"{fy - 1}-10-01" and
              dt.date.fromisoformat(r["end_date"]) + dt.timedelta(1) == dt.date.fromisoformat(acts[fy]),
              f"{what}: does not run from 1 October to the day before the act")
    elif r["event_kind"] == "shutdown":
        check(day(r["start_date"]) in t and day(r["end_date"]) in t, f"{what}: dates not in the CRS report")
    else:
        d = re.escape(day(r["end_date"]))
        check(re.search(rf"(?:106\(3\) and inserting\W+|\(3\) |ending ){d}", t), f"{what}: end date {r['end_date']} not in the law")

for r in next(iter(seed("legislative_gates")["rows"].values())):
    t = text(r["kb_file"])
    if t is None: check(False, f"gate {r['gate_key']}: no file {r['kb_file']}"); continue
    if r["is_verbatim"]:
        check(squash(r["requirement"]) in squash(t), f"gate {r['gate_key']}: marked as quoted, and the document does not say it")
    elif r["days"]:
        check(has(t, str(r["days"])), f"gate {r['gate_key']}: {r['days']} days not in the document")

a = seed("analytics")
for r in a["audit_posture"]["rows"]:
    t = text(r["kb_file"]); what = f"audit {r['metric_key']}"
    if t is None: check(False, f"{what}: no file {r['kb_file']}"); continue
    v = r.get("metric_value")
    if v is None or r["metric_key"] in COUNTED: continue
    n = {"percent": f"{v:g} percent", "dollars": f"{v / 1e9:.1f}"}.get(r["value_kind"], f"{v:,}")
    check(has(t, n), f"{what}: {n} not in the document")
t = squash(text(OIG + NFR[2025]) or "")
for r in a["audit_mw_categories"]["rows"]: check(squash(r["category"]) in t, f"weakness title not in the report: {r['category']}")
memo = [int(x) for x in re.findall(r"\((\d{1,2})\) ?[;:]", (text(SLOA) or "").split("Initial SLOA")[0])]
check(memo == [e["field_length"] for e in a["sfis_elements"]], f"SLOA field lengths differ from the 2012 memo: {memo}")

n = seed("nfr")["rows"]
for r in n["dm_nfr_year"] + n["dm_nfr_entity"]:
    fy = r["fiscal_year"]
    t = (text(OIG + NFR[fy]) or "") + ((text(GAO) or "") if fy == 2025 else "")
    for k in ("nfrs_issued", "nfrs_new", "nfrs_reissued", "nfrs_closed", "mw_total", "noncompliance_total", "mw_agency_wide", "nfr_count"):
        if r.get(k): check(has(t, f"{r[k]:,}"), f"FY{fy} {r.get('entity', 'Department')} {k} {r[k]:,} not in the report")

print(f"{done - len(bad)} of {done} typed figures match the document they cite")
for b in bad: print("  NO MATCH", b)
sys.exit(1 if bad else 0)
