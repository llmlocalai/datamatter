# CLAUDE.md — datamatter

Loads on top of `/Volumes/AI_DATA/CLAUDE.md`, which carries the DoD rules that
apply everywhere on this machine. Everything here is what is true *only* of this
app. Read that file's rules as still in force.

Next.js 15 + React 19 on Vercel (**datamatter.vercel.app**), **Neon serverless
Postgres as the single source of truth** via `lib/db.ts` + `lib/analytics.ts`.
Repo: `github.com/llmlocalai/datamatter`.

## The rule that matters most here

**Every figure that reaches a page names its source and its vintage**, and the
data layer enforces it: `lib/analytics.ts` only returns measure rows joined to
the `dm_load` row that produced them. If you add a query that returns a figure
without provenance, you have introduced a defect, not a shortcut.

There are no baked JSON snapshots any more. `app/api/data/` holds one file —
`knowledge_index.json`, the BM25 index that ships to the browser for
`/regulation`. Everything else lives in Neon and is replaced by a transactional
load. **Never hand-edit data to correct a number.** Fix the extract and re-run:

```bash
npm run refresh   # python3 scripts/etl_analytics.py --step all && node scripts/load_analytics.js
```

The ETL needs `pyarrow` for the warehouse, `openpyxl` for the -1 exhibit
workbooks and `pdftotext` (`brew install poppler`) for the weapons book, and it
reads `/Volumes/AI_DATA` directly, so it runs only on this Mac, never on Vercel.
A missing `pdftotext` does not fail the run — it produces a load with no
weapons-book roster and no `EXH-08`, which is the only control here that checks
these totals against a published figure, so the exhibit step warns loudly rather
than letting that pass unnoticed. Because the app reads Neon, a refresh reaches the live
site without a redeploy.

## The knowledge base collects and files; this repo publishes

Checked source by source on 2026-12-30. `AI_DATA/knowledge-bank` and
`apps/agent-server/spending` own download, filing and the parquet warehouse.
`apps/knowledgehub-bridge` builds its own tables in `data/reference/*.sqlite`.
Before writing an extractor here, look there first.

| Already there | Where | What this repo does instead |
|---|---|---|
| Files A, B, C, contracts, assistance | `warehouse/` | reads it, never downloads |
| P-1 and R-1 lines, PB2012 to PB2027 | `gold.sqlite` | parses its own rows for cost type, memo flag, budget activity and the footer tie-out. All 41,622 shared line-years agree to $1K |
| O-1, M-1, C-1 lines, FY2008 to FY2027 | `loa.sqlite` | same. `loa.sqlite` holds DISCRETIONARY money only, so its FY2027 P-1 request is $257.6B where the sheet totals $413.1B |
| OMB apportionments with approval dates, FY2022 on | `apportion.sqlite` | reads the days from the act to OMB's signature for `/execution/chain` |
| The Comptroller's budget page files | `_raw/11-Budget-Justification/_catalog/tracking.csv` | lists them on `/budget`, linked to the originals |
| Every document a typed figure cites | `kb_file` in `database/seed_*.json` | `scripts/check_seeds.py` finds each figure in it; `refresh.sh` runs it and warns |
| J-book XML as fields, PB2011 on | `jbook.sqlite` | reads the PDFs for structure and drafting |
| Collected documents and their status | `catalog.sqlite` | counts folders for `/sources` |

A new download belongs in the collector, not here. Nothing in this repo fetches
data from the network since 2026-12-30, when the last two sources moved:

- the submission calendar, now `Reference-Master-Data/submission_periods.json`,
  read by `step_currency`;
- Files A and B for every month, now `warehouse/account_periods`, read by
  `step_months`. The collector fills in the earlier months over several mornings.

`war_budget_*` in Neon is the old copy of the FY2027 page. Nothing here reads or
writes it since 2026-12-30. Drop it once the deployed site runs this code.

**A step runs only when what it reads has changed.** `STEP_READS` in the ETL lists
each step's sources, and `STEP_TABLES` the knowledge-base tables, which are hashed
by content because they are rebuilt daily. Add to them when a step starts reading
something new. The loader
keeps an extract the database already holds. `--step all --force` and
`load_analytics.js --full` override both.

## Scope: the mistake that is easiest to make here

`file_a` carries **five** agency identifier codes, not one:

| Code | Entity | In Department scope? |
|---|---|---|
| 097 | Defense-wide | yes |
| 021 | Army | yes |
| 017 | Navy | yes |
| 057 | Air Force | yes |
| 011 | Executive Office of the President | **no** |

Summing all five and calling it "DoD" overstates FY2025 obligations by
**$108.7B (7.0%)**. The earlier build did exactly that while labelling the total
"agency 097 = DoD". Control `SCOPE-01` now asserts no Department-scope figure
includes 011, and it blocks the load.

Use `scope = 'DOW'` everywhere. `'ALL'`, `'NON_DOW'` and `'AGENCY:<code>'` exist
so the difference can be *shown*, not so it can be summed by accident.

## Controls run inside the load transaction

`scripts/load_analytics.js` applies the schema, loads the seed and the measures,
then runs the control suite **before committing**. A `critical` failure rolls the
whole load back and the previous vintage stays published. Severity is a real
decision, not a label:

- **critical** — the extract is unusable (footing breaks, wrong scope, no vintage).
  Refuse the load.
- **high / moderate** — a genuine finding about the source data. Publish it
  alongside the data it concerns. `TIE-01` (File A vs File B obligations) is
  deliberately non-blocking for this reason: those two files really do disagree
  in FY2022 and FY2026, and that is a reconciliation finding, not a bug.

Controls and their rationale live in `database/seed_analytics.json`, the
implementations in the `CONTROLS` map in the loader. Add both halves or neither.

## The exhibit spine: rules that will silently produce wrong numbers if broken

The President's Budget "-1" exhibits (`dm_exhibit_*`) are the only source here
keyed to a **budget line** rather than to a Treasury account, which is why
`/program` is built on them. Four things about them are not stylistic choices.

**The grain is `(pb_year, fiscal_year)` and it is never collapsed.** Each book
restates three fiscal years — FY(pb−2) actuals, FY(pb−1) enacted, FY(pb) request
— so one fiscal year appears in three successive books with three different
numbers. That spread is the restatement history and it exists in no other source
here. A `GROUP BY fiscal_year` that drops `pb_year` destroys it and will look
like a tidy-up. `EXH-01` and `EXH-02` block a load where it has happened.

**Memo rows are kept, flagged, and never summed.** Four kinds restate money
already counted elsewhere in the same book:

| What | Where it hides |
|---|---|
| the whole **P-1R** exhibit | National Guard and Reserve equipment already inside the P-1 lines |
| `Include in TOA = N` | R-1 lines outside total obligation authority |
| `(MEMO NON ADD)` cost types | inside P-1 lines that are otherwise flagged `Add` — PB2021 line 5300 restates its own $369.1M by ship class |
| `Advance Procurement (CY)` | the subtotal of that line's own `C (FY x for FY y) (M)` rows |

They are flagged `is_memo` rather than dropped, because a total that silently
omits a whole exhibit cannot be explained on the page. Every query filters
`is_memo = false` by default, and `EXH-03` asserts nothing unflagged carries a
memo cost type.

**The fiscal-year figure is not always in the same column.** The exhibits change
shape between eras (Base/OCO, Less Supplementals, Discretionary/Reconciliation).
Two rules pick it, in order: the right-most column labelled *Total*, or — when
the year has no total column — the sum of that year's components. The PB2026
P-1R book stops at "FY 2026 Request" and "FY 2026 Reconciliation" with no total,
so a right-most-column rule alone publishes the reconciliation add as the whole
year. Which rule fired is recorded per row in `total_basis` (`EXH-05`).

**`EXH-08` is the only control on this site that checks whether the extract is
*right* rather than *self-consistent*.** The weapons book states the same request
these exhibits itemise, totalled by the Department: for all seven books that
state it, the non-memo P-1 and R-1 request lines equal the published procurement
and RDT&E figures exactly. It is what caught the advance-procurement subtotal
being counted alongside its own detail — $14.4B in PB2026 alone, in an extract
that passed every internal check. Do not weaken its tolerance to make a load
pass; a difference there means money has been gained or lost.

### The display spine is a second set of tables, and that is deliberate

`dm_exhibit_*` is the PROGRAM spine: p1/p1r/r1 across eight books, so a weapon
system's budget line can be followed through its restatements. `/program`, the
weapons-book crosswalk and `EXH-01`..`EXH-09` all depend on its grain.

`dm_pb_line` / `dm_pb_tieout` are the DISPLAY spine: all seven exhibits, the
latest two books, carrying the hierarchy the exhibit is printed in —
appropriation, budget activity, sub-activity or activity group, budget line item.
`/budget` is built on it. Do not merge the two; adding O&M sub-activity groups to
the program roster would flood it, and widening the program spine's account regex
would move `treasury_account` on rows the program pages join on.

**The memo rule is per exhibit and one of them runs the other way.**
`Include in TOA = N` means three different things:

| Exhibit | What the flag marks | Counted? |
|---|---|---|
| R-1 | rows outside total obligation authority | no |
| O-1 | the Indefinite Accounts block — the workbook publishes "OM Title" and "OM Title plus Indefinite" as two sheets whose difference is exactly these rows | no |
| M-1 | five negative **"Less Reimbursables"** offsets that the published M-1 total INCLUDES | **yes**, flagged `is_offset` |

Applying one rule across the seven exhibits is wrong in two directions at once
and nothing in the column itself says so. Likewise the **C-1 Mandatory
Reconciliation sheets are a breakout of projects already in that year's sheet**,
not money beside it: all 25 FY2027 projects appear in the FY 2027 sheet, 19 at
the identical amount. Adding them counts $2.68B twice.

**Discretionary is the year's total minus its mandatory columns, never the sum of
the columns that look discretionary.** C-1 prints Authorization, Authorization of
Appropriation, Appropriation and Total Obligation Authority for one project —
four measures of the same money, not four components — and adding them put every
construction project at three times its own total. `PB-02` blocks that.

**Every "-1" sheet prints its own column totals** on a "Total of Displayed Rows"
line above the header. `PB-01` re-sums `dm_pb_line` in SQL and compares. All 28
sheet-years across the PB2026 and PB2027 books tie exactly. **`PB-01` must read
the LINES, not `dm_pb_tieout`'s own counted and memo columns** — those come from
the same in-memory sums as the footer figure, so a control reading them checks
the extract against itself and passed a deliberate $1M corruption of an O-1 line.

### Execution detail and execution timing answer different questions

- **`dm_exec_*` cannot answer "when".** It reads **one File B submission per
  fiscal year**. The months are in `dm_account_month`.
- **Timing comes from contract action dates (`dm_fpds_*`)** and is labelled as
  contract obligations, about a fifth of Department obligations, never the whole.
- **`fund_life` is derived from the period of availability**, not published as a
  field, and it is the attribute that matters at a year end: annual authority
  expires on 30 September, multi-year and no-year does not. $631.9B of FY2026
  obligations, 51.4%, are annual. A year-end obligation rate that mixes the two
  answers no question.
- **From FY2026 the program activity NAME is null on every File B row.** The key
  identifies an activity; nothing reads it. Do not borrow a name from another
  year's row that happens to share a key.

### Execution by program year — the period of availability, not the fiscal year

A fiscal year's File B holds **every program year still executing in it**. FY2026
obligations at P10 are $1,363.3B, of which **$864.4B is FY2026 money**, $186.8B
FY2025, $22.8B FY2024, $16.1B FY2023, and $264.5B no-year. A rate that mixes them
answers nothing a program office asks, so `/execution` opens its File B section
with a program-year view (`lib/program-year.ts`, `/api/exec/program-year`,
`components/execution/ProgramYearExplorer.tsx`).

- **Program year = `beginning_period_of_availability`.** Carried as `bpoa`/`epoa`
  on `dm_exec_account` (File B) and `dm_exec_resource` (File A, every Department
  account — `dm_sbr_dim` keeps only forty TAS and must not be used as a
  denominator). Null means no-year, and nothing else: `POA-01` asserts it.
- **`POA-01` re-derives the years from the Treasury account symbol**
  (`017-2025/2027-1506-000`), which writes them independently of the column. Do
  not parse the symbol in page code as a fallback — that is a second, unchecked
  implementation of what the control checks. A database without the columns
  withholds the section.
- **`POA-02` (critical) foots the split**: File A accounts to the SBR total, and
  no File B account without the dimension row that carries its program year.
- **The rate is File A over File A** (obligations incurred / total budgetary
  resources), so it foots to the SBR; the amounts are File B's. Mixing File B's
  numerator with File A's denominator passes 100% wherever TIE-01 disagrees.
- **A later year's "available" is carried-in balance plus recoveries, not new
  money**, so a program year's rows across fiscal years never add up to a
  lifetime total. Show obligated-in-year and unobligated-at-end; never a
  cumulative percentage of the first year's resources — recoveries push it past
  100%.
- Still a position per submission, not a curve. What moves across the chart is
  a program year's life, FY by FY.

### Direct or reimbursable — execution is DIRECT unless it says otherwise

File B marks every row `direct_or_reimbursable_funding_source` (D/R). A
reimbursable obligation is work an account performs for a paying customer; when
the customer is another Department account, the same work is **also** that
account's direct obligation (O&M orders parts, the Working Capital Fund buys
them). A direct-plus-reimbursable total counts it twice. FY2025: **$212.9B of
$1,451.1B (14.7%)** reimbursable, $152.0B of it in the DWCF; FY2026 P10: $187.3B of
$1,363.3B (13.7%). The direct obligation rate is 73.4% in FY2025 where the
D+R rate reads 80.0%.

- **File A has no D/R column** (see `/raw-data`). Direct AMOUNTS always come from
  File B (`lib/funding.ts`). The direct RATE is File B direct obligations ÷ (File
  A total budgetary resources − spending authority from offsetting collections).
  Brought-forward balances cannot be split in File A, so for prior-year and
  revolving money the denominator still carries some reimbursable carry-in; the
  page says so. Never divide File B direct by raw File A TBR.
- **D+R survives only where it is the thing reported**: the Statement of
  Budgetary Resources, the TIE-01 File A/File B tie-out, and File C vs FPDS
  linkage (FPDS carries no D/R, so both sides stay D+R). Anywhere else a total
  is labelled direct, or shows direct and reimbursable side by side.
- Rollups carry `*_direct` / `*_reimbursable` beside the total
  (`dm_exec_account_fy`, `dm_exec_object_class_fy`, `dm_obligation_stage`,
  `dm_exec_fy`); detail filters on `dm_exec_detail.funding_source`. APIs take
  `side=direct|reimbursable|all`, default direct, and return 503 on a database
  that has the columns but not the load (`splitReady()`) — NULL is not zero.
- **`DR-01` (critical)** recomputes the split from the stage totals and, account
  by account, from the detail rows. **`DR-02`** (high) publishes the reimbursable
  share and fails if more than 0.1% carries no funding source. Both were proved
  able to fail (a $5B misstated direct figure, a nulled split, a $3B unresolved
  gap).

### Raw data — the files before anything is done to them

`/raw-data` (Method) shows the first five records of every file the ETL reads,
every column, file order, file names: File A, File B, the three File C files,
FPDS contracts, assistance, all 32 PB exhibit workbooks, and the submission
calendar (`step_raw` → `raw.json` → `dm_raw_source` / `dm_raw_row`).

- Values are stored as the text the file holds. Workbooks are read with the
  standard library (zipfile + ElementTree), not openpyxl, so a cell is shown as
  stored; null and `""` are different and are rendered differently.
- Parquet samples: the newest `fiscal_year=` partition; award files the newest
  `vintage=` and `fy=`. `total_rows` is the whole dataset from parquet footers.
- The submission-calendar sample rides in `currency.json` as `raw_sample`
  (outside `rows`, so the loader ignores it); `raw` runs last in `--step all`.
- **`RAW-01` (critical)**: every record has one value per column; every file a
  current load's figures come from has a sample (including each (PB year,
  exhibit) with lines loaded); File A/B sample periods equal the published SBR /
  stage periods; the contract sample's vintage equals the contract load's.
- Nothing on this page is a figure. Do not compute from `dm_raw_row`.

### The warehouse does not know how old it is — CUR-01 does

The account files carry the submission period they were extracted at, and a
period number means nothing on its own. Beside the published calendar it means
everything. Measured on 2026-09-10: the warehouse held **FY2026 P09** (June,
revealed 2026-07-31) while **FY2026 P10** (July) had been revealed on
**2026-09-01** and was not in it — because the warehouse snapshot was taken on
**21 August**. Nothing on the site could say so, so it showed June as current.

`step_currency` reads the knowledge base's copy of the submission calendar into
`dm_submission_period`; `CUR-01` reports how many periods behind the load is;
`/execution` opens with a currency banner naming the period held, the warehouse
snapshot date, and the newer period that exists. The collector fetches the calendar
each morning. Without a copy the step writes nothing, warns, and leaves the previous
calendar with its own fetch date.

Note what this is NOT: nothing in the ETL can make the warehouse newer. The fix
for staleness is rebuilding the warehouse snapshot, which happens outside this
repo. The site's job is to say how old it is.

**The FPDS lag is separate, real, and reproducible.** Contract data trails by
about three months and moves forward exactly one month per warehouse vintage:
vintage 2026-07-06 is dense through March, vintage 2026-08-06 through April. A
closed year is dense in every month (FY2025 September: 468,426 actions). So the
reporting frontier is a property of the source, not of the extract — do not
"fix" it by widening the window.

### One bad control must not take the load down

Each control runs inside a `SAVEPOINT`. A control that raises a database error
aborts the enclosing transaction, and every control after it then fails with
"current transaction is aborted" until the load itself dies — catching the
JavaScript exception is not enough, because the damage is on the connection.
CUR-01 shipped with `ORDER BY ... LIMIT` inside a `UNION` branch and killed a
whole load of real measures over its own typo. Rolling back to the savepoint
makes a broken control one recorded failure instead of a refused load.

### Three answers to "when", and what each one covers

`accounts/file_a` and `accounts/file_b` hold **one submission per fiscal year**.
They say where a year stands. `account_periods` holds **every month collected**, and
`dm_account_month` is read from it: every account, to the month.

- **A row is a position to date.** Never add two months of one year. A month's own
  activity is its position less the month before, and only when both are held.
- October and November are filed together, as P02.
- `MON-01` (critical) ties the months to their components and to the SBR. `MON-02`
  lists the published months not held. Never draw a line across a missing month. A month
  the collector asked for and DoD never filed (`empty:periods:` in the collector's
  manifest, `dm_submission_period.not_filed`) is named and not counted as missing.
- `TIE-02` and `dm_sf133_tie` hold the SF 133 against File A for every account and
  month (`step_sf133`). A gap is a finding about one of the two reports, never a reason
  to refuse a load. The knowledge hub makes the same comparison in `kh_why.py`, written
  separately on purpose: on 2026-12-30 the two disagreed, and that found two mistakes.
- The chain and timeline pages still use the contract-based ramp and the modelled
  months. Replace those once whole years are held.

Timing to the day comes from contract action dates, and that is a **third** of
Department obligations — 33.8%, 34.3%, 34.3%, 32.0%, 33.9% for FY2021–25 — not a
fifth, and not the whole. `getContractCoverage` measures the share from the two
totals the site already publishes so the figure cannot drift away from the data;
the page prints it beside the chart. The largest block the curve does not cover
is personnel compensation and benefits, $586.2B or 40.4% of FY2025, which is paid
on a schedule and has no year-end timing question in it — which is the honest
argument for the curve, and it belongs on the page rather than in a defence of it.

File C carries 11 submission periods a fiscal year and looks like a way round
this. It is not: it is account-linked award data whose linkage falls to 3.1% by
FY2025 (`FILEC-01`, `FILEC-02`), a far smaller subset than FPDS rather than a
broader one.

### The extent of a file is not its latest date

The FY2026 contract extract runs to **2026-08-04** and is substantially complete
only to **30 April**: October–April carry 280,000–400,000 actions a month, May
carries 75,000, and June–August carry 180 between them. Reading the maximum
action date as the extent of the file drew the cumulative curve flat for three
months, reported ten whole months observed where there were seven, and compared
seven real months of the live year against ten of every prior year — which put
every sub-agency's pace at **68–99%** of its own norm when the true figures are
**104–127%**.

`_reporting_frontier` derives it instead: a fiscal month is observed when it
carries at least half the median month's action count, and the frontier is the
end of the last observed month counting **consecutively** from October. A gap in
the middle of a year is a hole in the data, not the end of it, and stopping at
the first gap surfaces the hole rather than hiding it. `TIME-04` recomputes the
rule in SQL and blocks a load that publishes a different one. **Every pace,
projection and same-point comparison is measured to the frontier.**

### The default fiscal year is the one being executed

`lib/fiscal.ts` holds it: `pickFiscalYear` returns the year the reader asked for,
else the current fiscal year, else the newest the extract holds. Do not
reintroduce `closed[closed.length - 1]` as a page default — it opened the whole
site on the last year that closed, which in September is the wrong year to be
looking at. The cost of the current year is that every figure on it is
period-to-date and has to say so, on the tile rather than once at the top.

The exception is a figure whose meaning depends on the year being complete: a
File C linkage share read off a part-year snapshot measures the snapshot, not the
Department (`FILEC-02`), so the front page keeps those two tiles on the last
closed year and names the year on the tile.

### Signals are questions, and the statistics have to be robust

Every signal compares a category with **its own prior years**, never with a
Department-wide average: these categories differ by three orders of magnitude and
a shared threshold only ever selects the largest of them.

- **Median and scaled MAD, not mean and standard deviation.** With four or five
  observations one unusual year drags a mean far enough to hide the year after
  it, and FY2021–22 carry supplemental money landing in months the base budget
  does not use.
- **Floor the scale and cap the result.** An unfloored MAD on a nearly flat
  history produced a z of **416** — a number that says nothing except that the
  denominator was small. Floored at 5% of the median, capped at 99, and the page
  says a capped value means "far outside its own history" rather than a
  measurement.
- **A key must be present in every complete year to produce a comparative
  signal.** A key kept in four of five years is a five-year history with the
  *small* year missing, and dropping it inflates every deviation measured against
  the rest.
- **Concentration at a year end is the shape of an annual appropriation, not a
  finding.** Publish it as the baseline the deviations are read against. Nothing
  here observes impropriety; the page says "worth asking about" and prints the
  evidence and the method beside every signal. Several of the largest signals are
  certainly ordinary — a multiyear definitisation or an exercised option lands as
  one very large action with nothing unusual in it beyond its size.
- **Small categories need their own level.** Furniture, food and office supplies
  cannot reach the eighty largest four-digit product codes in a $490B year, so a
  dollar threshold quietly decides they do not exist. They get a supply-group
  dimension and an exemplar bucket down to $250K.

### The justification books: two grains, and the book grain is the one that drifts

`/jbook` is built on every justification book in `11-Budget-Justification` —
**2,058 book identities over 4,555 editions, PB1998 to PB2027**, across O&M,
procurement, RDT&E, MILCON, BRAC, family housing, the working capital fund, the
health program and the rest. Two grains, and they answer different questions:

- **Book grain** (`dm_jbook_book`, `_book_year`, `_book_section`, `_book_skeleton`,
  `_book_exemplar`) — structure and measurement for every book, every year.
- **Exhibit grain** (`dm_jbook_exhibit`, `dm_jbook_section`, `dm_jbook_skeleton`,
  `dm_jbook_style`) — R-2 and R-2A exhibits inside the CURRENT Defense-Wide
  RDT&E books, with bodies. Do not merge them; do not widen the exhibit parser
  over the archive, which would put 4,600 books' prose into Neon.

**The grain is `(book_key, pb_year)` and it is never collapsed.** A book identity
persists across editions and each edition restates its own format: DISA's OP-5
printed "C. Reconciliation of Increases and Decreases" from PB2012 to PB2021 and
has not since. That drift exists in no single book, and a `GROUP BY` that drops
`pb_year` turns twenty-nine years of format history into a book nobody
published. `JB-01` (critical) re-counts every header against its own editions and
every edition against its own section rows, and blocks the load.

**The skeleton is weighted, and the weighting is the point.** Each book's
skeleton is measured across its OWN editions on a three-year half-life, so what
a book does now outranks what it did in PB2011. `JB-02` re-derives every
weighted share from the section rows and the edition weights — the independent
path — and fails on a 0.15-point disagreement. Sections a book has stopped
printing are shown as drift, never scaffolded into a new draft.

**Bodies are held for current books only** — a book's own two most recent
editions, capped per section. The archive is several gigabytes of prose and none
of it belongs in a page database. A historical book therefore contributes
structure and word bands and no text, and the page says so. `JB-03` fails an
exemplar from outside that window or one that does not name its file and page.

**Time-sensitivity is measured, not asserted.** 23% of all sections carry dated,
scheduled or milestone language; the share is recorded per section so a drafter
is shown where a book goes stale first. A draft whose section carries none where
the published versions carry one in half their editions is warned, not blocked.

**A book states its own PB year on its cover and the folder states another.**
Where they differ the DOCUMENT wins (`pb_basis = 'document'`), because a book
filed under FY2010 that says FY2009 on page one is a FY2009 book filed late, and
the folder's word puts it in the wrong year of its own history.

**Nothing drafts a figure.** The scaffold is bracketed placeholders; the local
model is instructed to write a placeholder rather than a number it was not
given; and the readiness check BLOCKS a save on a placeholder left behind. A
blank is obviously unfinished, a fabricated figure survives review.

### The chat, and the model chain behind it

The landing page carries a chat. Behind it is a **chain of three models, tried in
order and never upward**: the big local model on the Mac Studio, the smaller one
beside it, then a commercial model over the public internet. `lib/llm.ts` is the
only module that knows how any of them speak (Ollama's `/api/chat`, or an
OpenAI-compatible `/chat/completions` for the third). `docs/LOCAL-LLM-SETUP.md`
is the runbook for the machine end.

- **Every answer names the model that produced it.** An answer from the
  commercial fallback is not the same artifact as one from the tuned local model
  — it has not read the justification books — and a reader who cannot tell them
  apart is being misled about where the sentence came from. The page prints the
  link that answered, and the reason for every fallback, as they happen.
- **Fallback happens before the first token, never after it.** Once a link has
  emitted text the reader is already reading it; restarting on a second model
  would rewrite a paragraph under their eyes. A failure after the first token is
  reported as a truncated answer, which is what it is.
- **The far end is NOT raw Ollama, and assuming it was cost a day.** The Mac
  fronts two OpenAI-compatible servers and exposes Ollama to nothing:
  `gateway.py` on funnel :443 (shared secret, model allow-list, buffered
  responses) and `agent-server` on funnel :8443 (hashed keys with scopes,
  `/v1/models`, real streaming). datamatter uses **agent-server on 8443**, with
  its own `chat`-scope key. `LOCAL_LLM_API=ollama` still exists for a
  deployment that really does expose Ollama; nothing here may assume it.
- **Never reconfigure a funnel port.** Tailscale Funnel allows exactly three per
  tailnet and all three are allocated — 443 `gateway.py`, 8443 `agent-server`,
  10000 DeepTutor. Taking one off to make room for something new takes another
  product offline; it is documented in
  `apps/deeptutormac/deeptutor/DEEPTUTOR_MAC_HOSTING_SOP_QA.md`, and this is
  exactly how `aibrainbank` went dark on 2026-09-11.
- **A model is used only if the server offers it.** `/v1/models` is checked
  first, so a wrong tag is a named `model-missing` state rather than a silent
  failure — or, against raw Ollama, rather than a multi-gigabyte pull.
- **Nothing is logged** — not a prompt, not a completion, not a key, by the site
  or by the proxy. The footer says no controlled unclassified information
  transits this site; a `console.log` of a question in a Vercel function would
  make that false. Errors report the STATUS, never the body, and neither the
  funnel hostname nor any key reaches the browser.
- **The perimeter already existed.** Both servers above authenticate, so this
  repo adds no proxy of its own; one was written and deleted the same day
  because it duplicated `gateway.py`. Whatever is exposed must authenticate —
  never funnel straight to 11434.
- **What the model writes is screened.** A model trained on the books has read
  every PBD reference in them; `/api/jbook` action `compose` runs the forbidden
  lexicon over the model's own output before it reaches the composer.
- **Offline is a normal state.** The Mac sleeps. The page says which link is
  down and why, and keeps working; `/regulation` is the retrieval half and needs
  no model at all.
- **Retrieval is shared, and it retrieves the TEXT.** `lib/knowledge-index.ts`
  holds the BM25 scoring that `/regulation` and the chat both call — two
  implementations would drift. `lib/ask.ts` retrieves the books' own passages
  (both grains), the per-book skeleton, the site's measures, programme lines,
  control findings, defined terms and the wiki. The first cut retrieved COUNTS
  of books and no book text and no figures, which is why the chat read as a
  model that had never seen the corpus.
- **`plainto_tsquery` ANDs every word of the question** — "How does a Mission
  Description open in a DARPA R-2?" becomes `'mission' & 'descript' & 'open' &
  'darpa' & 'r' & '-2'`, which matches nothing, silently, every time. The
  significant words are OR-ed and then RANKED: section title match first, then
  the question's phrase, then how many distinct words landed. A passage clearing
  none of those is dropped — a citation on an irrelevant passage claims the
  corpus answered when it did not.
- **`dm_control_result` carries no `load_id`.** The loader replaces the table
  wholesale and `/controls` reads it with no join; joining `dm_load` there
  returns zero rows and reports "0 of 0 assertions pass" on a database with 489
  passing.

### The crosswalks are derived, and say so

Two joins leave the exhibits, and neither source carries the other's key:

- **budget line → weapons-book system** (`dm_exhibit_weapon_link`)
- **budget line → FPDS acquisition program code** (`dm_exhibit_program_link`)

Every row records `match_method` and `match_evidence` so a reader can reject one
match without distrusting the rest, and an ambiguous designator produces **no
row** rather than a guess. A designator written as a single run of characters is
not evidence on its own: "PATRIOT P3I" yields `P-3`, which is the Orion, and
matching on it files an air-defence missile's contracts under a maritime patrol
aircraft's budget line. It needs a shared significant word to corroborate it.
`EXH-09` blocks a load where a link names no evidence. Never present either
crosswalk as a Department-published mapping.

### Where the chain narrows

`/program` follows a budget line as far as these sources go, and the page says so
at each step, because the loss happens in the sources rather than in the extract:

1. **budget line → Treasury account** — exact. The exhibit symbol `1506N` and the
   Treasury symbol `017-1506` differ only by the organisation letter.
2. **account → File A execution** — exact, but no longer line-specific. File A
   carries no budget line at all, and several lines share an account. Nothing may
   attribute an account obligation to one of the lines inside it.
3. **account → contract** — a window onto the quarter of the contract file that
   carries an acquisition program code, and the obligation on an action is never
   split across the accounts named on it.

`/traceability` is the page about that break. Do not write copy on `/program`
that implies the chain is tighter than this.

### The refresh is scheduled, and it is the last link of a longer chain

Upstream jobs outside this repo keep the warehouse current: the collector lands
zips at 03:15, `com.dodfm.usaspending-refresh` rebuilds `warehouse/accounts` when
the zip set changes (07:20 backstop), and `refresh-award-warehouse.sh` adds each
contract/assistance vintage. Until 2026-10-13 nothing ran datamatter after them:
the warehouse reached FY2026 P11 and contract vintage 2026-09-06 on 6-7 October
while the site stayed on the 19 September load. `scripts/com.datamatter.refresh.plist`
had existed since August and was never installed.

`scripts/Install-Refresh-Schedule.command` (double-click) installs
`com.datamatter.refresh`: WatchPaths on `data/usaspending` plus a 09:40 backstop.
`scripts/refresh.sh` then does nothing unless the warehouse parquet digest
changed or the last good run is a week old; otherwise migrate → ETL `--step all`
→ load → knowledge index → verify → `VERCEL_DEPLOY_HOOK` from `.env.local`.
It never starts twice within an hour.
It skips while either upstream lock exists or a parquet is under 15 minutes old.
A failed step writes `/Volumes/AI_DATA/logs/DATAMATTER-REFRESH-ATTENTION.txt`
and leaves the stamp, so the next fire retries. Log:
`/Volumes/AI_DATA/logs/datamatter-refresh.log`.

- `FY_RANGE` follows the account warehouse's `fiscal_year=` partitions, so a new
  fiscal year enters the load when the warehouse first carries it.
- Warehouse vintages are the newest FILE under the folder (`warehouse_vintage`),
  not the folder's own mtime, which an in-place rebuild does not change.
- **Neon quota is a failure mode that looks like missing data.** On 2026-10-13
  every query returned "Your account or project has exceeded the quota", and the
  `*Ready()` guards reported it as "not in this database yet". It happened again on
  2026-11-28, after crawlers walked the endless `/program` filters. Since 2026-12-30
  the guards report "not loaded" only when a table or column is really absent
  (`notCreated` in `lib/schema.ts`). Any other error is thrown, so a build fails
  instead of publishing "not loaded" pages. Never write `catch { return false; }`
  around a query: pages are static between deploys, so one lost connection would be
  published until the next one.

### When the site shows new data

**On a deploy, and at no other time.** `refresh.sh` loads and then redeploys. It is
checked daily at 09:40 and whenever the warehouse folder changes, runs only if the
warehouse changed or a week has passed, and never starts twice within an hour.

- Pages are static between deploys (`revalidate = false`). `/execution` and `/jbook`
  re-render daily, for the day count and the model status only.
- `lib/db.ts` keeps every plain read for the life of one deployment, so the pages and
  endpoints that take a filter query Neon once per distinct address per deployment.
- A link to a page that runs a function per visit takes `prefetch={preload(href)}`
  (`lib/routes.ts`) or `prefetch={false}`. Next preloads every link that scrolls into
  view, and `/sbr` alone ran 40 case pages per visit that way.
- Tables people write to are never kept. A write calls `revalidatePath` for
  `/sbr/[case]` and `/jbook`, so an edit shows at once.
- Do not add timed refreshes for data. A re-render between loads reads the same rows.
- `npm run verify` clears `.next/cache/fetch-cache`: outside Vercel every build shares
  one cache name, and without the clear it checks last month's rows, not the load.

### The release order: migrate, refresh, deploy

**The build prerenders every page against the live database.** A query naming a
column the database has not been migrated to yet does not fail a request — it
fails the BUILD, and the deploy with it. Three steps, in this order:

```bash
npm run migrate    # schema only. Idempotent, safe on a live site, seconds.
npm run refresh    # ETL + load + knowledge index. Minutes.
git push           # the deploy, which prerenders against the two above.
```

Pushing first is what broke the FY2026 frontier release:
`column y.frontier_day_of_fy does not exist`, and `next build` exited 1 over one
section of one page. `npm run verify` before pushing catches it, because it runs
the same prerender against the same database.

`scripts/apply_schema.js` used to apply `schema.neon.sql` — the FY2027
war-budget schema, not the analytics one — and connected with
`rejectUnauthorized: false`. It now applies both schema files and verifies the
certificate like the loader.

**The read-side guard, and what it must never do.** `lib/schema.ts` lets a page
ask whether the columns it needs exist, so a code deploy that lands ahead of a
migration withholds one section instead of taking the site's build down.
It must not fall back to the old column. On this release the only candidate
fallback for a missing reporting frontier was the year's last action date —
exactly the value the frontier replaced — so a fallback would have quietly
restored the bug the frontier was added to fix. A missing column means the
figures are unavailable, and the page says so.

### Schema changes on an already-loaded database

`schema.analytics.sql` runs on every load and is `CREATE TABLE IF NOT EXISTS`
throughout, which does nothing to a table that already exists. **A new column on
an existing table therefore needs an idempotent `ALTER` in the upgrades section
at the foot of that file**, or the load fails on an INSERT several tables in,
after doing the work — which is how the File C submission-period columns reached
Neon a load late. New tables need no entry. Keep the ALTERs rather than squashing
them: a database that has not been loaded since before the change is exactly the
one that still needs them, and a column added this way must be nullable or carry
a default because the table is not empty.

The loader compares its `COLS` map against `information_schema` before it writes
anything and names every missing column at once, so drift is reported up front
rather than discovered mid-load.

### The NFR record: the unit everyone names is the unit nobody publishes

`/nfr` is the audit-finding page, and the first thing it has to say is what it
is not. **A Notice of Findings and Recommendations is not a public document.**
What the DoD OIG publishes each year is the COUNT of notices issued, reissued
and closed, a per-entity table behind that count, and a roster of the
Agency-Wide material weaknesses. So the finest grain available is the material
weakness, the ten-element audit-risk object is built at that grain, and no copy
anywhere may imply a notice population was obtained. Never describe a row here
as an extracted NFR.

**The source supplies its own check, and it is the only real one.** Each report
prints both the per-entity table and the Department total. A table whose rows do
not foot to that total is a transcription error, not a disagreement in the
source. `scripts/build_nfr_seed.py` refuses to emit such a year at entity grain
and `NFR-01` blocks a load where one reaches the database. This is how the
FY2018 table was caught four short of its own published 2,410, and how a
plausible-looking set of FY2019 sub-allotted rows was caught overshooting by 56.
FY2018 is therefore published at year grain only. Do not "fix" it by adjusting a
row until it foots.

**The roster is paired across years by `mw_key`, and that pairing is ours.** The
systems weakness was printed as *Financial Management Systems and Information
Technology*, then *Legacy Systems*, then *Financial Management Systems
Modernization*, without the condition changing. A roster keyed on the printed
title reads those renames as closures and new findings. Every row keeps
`printed_label` beside the key so a reader can reject the pairing without losing
the count, exactly as `match_evidence` works on the crosswalks.

**FY2023 has no roster and gets no column.** DODIG-2024-114 states 28 Agency-Wide
material weaknesses and refers the roster to an appendix that is not in the
released text. Drawing that year with every weakness absent would turn a gap in
the record into a year of closures. A count without its roster is published as a
count.

**Element 10 is computed, never written.** `basis` on every element is `reported`
(the cited document states it) or `derived` (this site read it out of the
narrative), and the extract writes nine elements. The outcome is derived from
`dm_nfr_mw` at build time and re-derived by `NFR-05` at load time, because an
outcome asserted beside the evidence it summarises is a restatement with a
verdict printed on it. Most of the object is `derived`, and the page says so
element by element rather than once at the top.

**`coverage` is about THIS SITE, not about the Department.** It scores whether
the sources here could test an assertion of that kind: 1 testable, 7 partial, 18
absent of the 26. The absences are the finding. The published execution files
exist to report budgetary execution to the public and carry no journal entry, no
user, no trading partner, no receipt and no proprietary balance, so a remediation
system has to be built where the transactions are. Do not soften an `absent` to
`partial` because an adjacent field exists.

**The remediation chain on a weakness page is marked `design` from step 4 on.**
Steps 1 to 3 carry the root cause, the expected relationship and the data
requirement from the record. Steps 4 to 9 are a design, and nothing on this site
evidences that any of it was built or works. The chips say which is which; do
not present the chain as a capability.

**A seed's `extracted_at` is the LOAD time, not the generator's.** `dm_load` is
unique on `(dataset_key, vintage, extracted_at)`, and `seed_nfr.json` is
regenerated annually rather than on every refresh. Passing `generated_at`
straight through made the second `npm run refresh` after a release die on that
key, having already reloaded every staged measure. `curated_audit` has always
passed `new Date().toISOString()` for this reason; `curated_nfr` now does too,
and keeps the generator's timestamp in the load's notes where it belongs. Any
future seed loaded from a file committed to the repo has the same exposure.

**A falling NFR count is not improvement.** A notice leaves the population when
it is closed, when it is merged, when its entity stops being separately audited,
or when the audit approach changes what is tested. Two of those happened inside
FY2018-FY2025. Never write copy that reads the trend as progress.

### SBR assurance: the one weakness this data can actually test

`/sbr` works the Budgetary Resources material weakness end to end, because File A
IS the Statement of Budgetary Resources and `/nfr` scores it the only one of the
twenty-six these sources can reach. `scripts/sbr_assurance.js` holds the test
catalogue and its SQL together; `scripts/sbr_run.js` executes it **inside the
load transaction**, so every `npm run refresh` is a monitoring cycle and the run
history is the control-performance evidence.

**A test is not published unless its exceptions mean something.** Two obvious
ones were written, run against the real population, and withdrawn as
`not_testable` rows that state the reason:

| Withdrawn | Why |
|---|---|
| component footing per account | File A publishes the seven positive sources of authority and none of the deductions, so components exceed the total on 231 of 943 FY2025 accounts by $226.1B. At Department scope the deductions net out and `SBR-02` passes, which is exactly why it looked testable at account grain. |
| gross outlays vs resources per account | Outlays include payment against PRIOR-year obligations, so a third of accounts "fail" by design. Meaningful at Department scope (`SBR-03`), meaningless per account. |

A third, `SBR-N03`, is the one that matters: **no published file carries an
obligating document reference on an SBR line**, so the test that would answer
the weakness rather than describe it cannot be run here at all. Name it; do not
approximate it with something reachable.

**Department-scope control does not imply account-grain test.** `SBR-01` passing
at Department scope says nothing about whether the identity holds per account —
it happens to (`SBR-P01`, zero breaks in 5,310 account-years), and that is
published as assurance BECAUSE it is evidence, not decoration.

**Three assertions are published as passing** (`SBR-P01`..`P03`). If one starts
producing exceptions that is a finding about the extract and it appears in the
same run history as everything else. Do not delete a passing test to tidy up.

**`SBR-X06` is a question, not an accusation.** Obligations on expired authority
beyond the recorded upward adjustments: adjustments to an expired account are
lawful under 31 U.S.C. 1553(a) and new obligations are not, and these files
cannot tell the two apart. It excludes accounts absent from File B, which are
already reported by `SBR-X05` and would otherwise be flagged twice for one
missing row. Never write copy that reads its 176 FY2025 exceptions as violations.

**The risk score is built to be argued with.** Five components, each with the
sentence that justifies it, in `dm_sbr_case_factor`. Exposure is scored on a LOG
scale against a working materiality of 1% of Department budgetary resources, so
a small exposure keeps a position in the queue instead of rounding to nothing.
Materiality is this site's working threshold and the page says so; it is not the
auditor's.

**Derived and user-owned are separate tables and the load must never confuse
them.** `dm_sbr_case`, `_case_factor`, `_exception`, `_run`, `_confidence` are
replaced every load. `dm_sbr_case_state` and `dm_sbr_case_event` are entered by
people and the load never deletes from them — a load that replaced them would
erase the remediation record every time the warehouse refreshed. They carry no
`load_id` and are read WITHOUT joining `dm_load`, the same trap `/controls` hit
with `dm_control_result`.

**A case cannot be closed while the current load still raises its exceptions.**
`/api/sbr` returns 409 and offers `accepted_risk` instead. That precondition is
the entire point of the programme: it is what stops a corrective action being
reported complete while the control it was meant to install never operates.

**The local model proposes; deterministic code decides and writes.** `lib/sbr-agent.ts`
hands the model a facts block that SQL assembled and nothing else — no tools, no
database. It is instructed not to conclude that a misstatement exists and not to
write a figure that is not in the block. Output is stored as a PROPOSAL on the
case timeline, attributed to the link that produced it, and recording one is a
separate act by a named person. `/api/sbr?action=context` publishes the exact
block, because an artifact whose inputs cannot be inspected is not reviewable.
Deterministic actions need no model and keep working when the chain is down.

**Writes are gated on `SBR_TOKEN`**, the same posture as `JBOOK_TOKEN`. Unset
means writing is closed, which is right for a public deployment: nothing
anonymous may move a remediation case. Deterministic reads stay open.

**The planner has no statistics for rows inserted in the same transaction.** The
anomaly query runs in 34ms standalone and took minutes inside the load until the
observations were materialised into a temp table with an `ANALYZE`. The suite
also analyses `dm_exec_resource` and `dm_exec_account_fy` before any test runs.
A load that appears to hang on `· schema` is usually an orphaned backend from a
killed run holding locks, not a slow query.

**Do not list the cases in `generateStaticParams`.** It made every build render some
1,520 case pages and 19,000 queries, and from 2026-12-19 most builds died on "out of
memory" or "Connection terminated unexpectedly" from Neon part way through. The list
is empty now: a case page is built on its first visit and kept, and a build
runs about 700 queries.

**Do not add a `loading.tsx` above a page that can answer 404.** A loading boundary
sends status 200 before the lookup has run, so an unknown case, or a page whose query
failed, reports success and can be cached as one.

## Things the data will not support — do not assert them

- **File C vs award files is not an error estimate.** They are two reporting
  chains. The ratio measures *linkage completeness* (18.2% in FY2021 → 3.1% in
  FY2025). A dollar absent from File C is not a dollar that was not obligated.
- **Hearing filenames carry the acquisition date, not the hearing date.** Never
  label a hearing "upcoming" or print a hearing date from this corpus.
- **Counting files is not measuring findings or quality.** A GAO report is not a
  finding; a folder with five PDFs is not a "high quality" justification.
- **Never write copy asserting the data does not contain something.** An empty
  result means the filter matched nothing.
- Obligations are not outlays, and outlays are not a subset of the current year's
  obligations — they include payment against prior-year obligations.
- Set-aside and extent competed are different FAR fields answering different
  questions. The warehouse carries extent competed and pricing as names, not
  the single-letter FPDS codes.
- Mark in-progress fiscal years. The source says so itself in
  `submission_period` — anything not ending `P12` is period-to-date.

## Naming

The FY2025 AFR calls itself a statutory report and uses Department of Defense. It
says **Department of War** may be used in other communications under Executive
Order 14347, and framing on this site does. Anything naming an actual
field, code, or source system keeps the source's own name (**DoD**, agency 097,
USASpending, FPDS). The convention is stated on `/sources`; do not mix the two
silently in either direction.

## Practical

- `DATABASE_URL` lives in `.env.local`, gitignored. **Never** read it into a
  response, paste it into a file, or commit it. TLS certificates are verified —
  do not reintroduce `rejectUnauthorized: false`.
- `npm run verify` = clear `.next/types` and the read cache, `tsc --noEmit`, `next build`. Without the
  clear, a deleted route's leftover types fail the check. The build prerenders every
  page against the database, so a bad query or a non-serialisable prop fails the
  build instead of the deploy. Run it before pushing. **It is not enough on its
  own.** Route handlers under `app/api/` are never executed by a build, and a
  page that reads `searchParams` opts out of static generation, so both can 500
  at request time against a build that was green. Start the server and request
  every page and every endpoint. An ambiguous column is the recurring shape of
  this bug: `vintage` exists on `dm_program_fy` and `dm_load`, `row_count` on
  `dm_pb_tieout` and `dm_load`. **Qualify every column in a query that joins
  `dm_load`.**
- **A new control is not finished until it has been made to fail.** Corrupt the
  staged extract, re-run the load, and confirm the control catches it. Load
  it with `--full`: without it the loader keeps the good rows it already holds and
  the control passes on data it never saw.
- **A control must RECOMPUTE, not read back.** Both controls that failed this
  test read a summary the ETL had already written: `PB-01` compared
  `dm_pb_tieout`'s counted and memo columns with its own published column, all
  three from the same in-memory sums; `TIME-04` bounds-checked a frontier instead
  of re-deriving it. Each passed the exact corruption it existed to catch. A
  control that reads the extract's own answer is a restatement with a pass/fail
  printed on it.
- **`Claude outputs/` is inside the repo and `tsconfig.json` includes `**/*.ts`.**
  A draft copy of a source file left in that folder is TYPE-CHECKED by
  `next build`, and it fails on the relative imports that only resolve from
  `lib/` -- which is how a green local build shipped a red Vercel build:
  `Cannot find module './db'` from `Claude outputs/lib_sbr.ts`. The folder is now
  in `exclude` alongside `.staging`, and drafts of files that exist in the repo
  proper do not belong there at all: three of them were already stale copies of
  the real file by the time they were committed. Deliverables (images, posts,
  notes) are fine; source is not.
- Formatting crosses the server/client boundary as a **key** (`format="int"`),
  never as a function prop.
- Vercel functions cannot scan the parquet warehouse. Do not "improve" a route by
  making it read `/Volumes/AI_DATA` at request time; it will work here and fail
  in production.
