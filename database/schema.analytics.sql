-- ============================================================================
-- datamatter analytics schema  (Neon Postgres)
-- ----------------------------------------------------------------------------
-- Provenance-first. Nothing lands in a measure table without a dm_load row,
-- and no dm_load is complete until its control tests have recorded a result.
-- Every measure table therefore carries load_id; every page renders vintage.
--
-- Money is stored in DOLLARS (numeric(20,2)), never thousands. The dm_pb_* tables
-- are the exception: they keep the exhibits' own $K, in columns named *_k.
-- ============================================================================

-- ---------------------------------------------------------------- registry --
CREATE TABLE IF NOT EXISTS dm_dataset (
  key             text PRIMARY KEY,
  label           text NOT NULL,
  source_system   text NOT NULL,
  source_path     text NOT NULL,
  grain           text NOT NULL,
  description     text NOT NULL,
  refresh_cadence text NOT NULL DEFAULT 'daily',
  limitations     text NOT NULL,
  sort_order      int  NOT NULL DEFAULT 100
);

-- One row per (dataset, extraction). This is the vintage every page cites.
CREATE TABLE IF NOT EXISTS dm_load (
  id            bigserial PRIMARY KEY,
  dataset_key   text NOT NULL REFERENCES dm_dataset(key) ON DELETE CASCADE,
  vintage       date NOT NULL,
  extracted_at  timestamptz NOT NULL,
  loaded_at     timestamptz NOT NULL DEFAULT now(),
  row_count     bigint NOT NULL DEFAULT 0,
  etl_script    text NOT NULL,
  etl_version   text NOT NULL,
  is_current    boolean NOT NULL DEFAULT true,
  notes         text,
  UNIQUE (dataset_key, vintage, extracted_at)
);
CREATE INDEX IF NOT EXISTS dm_load_current_idx ON dm_load (dataset_key, is_current) WHERE is_current;

-- ------------------------------------------------------- control framework --
-- Validation rules expressed as internal control over reporting, not unit tests.
CREATE TABLE IF NOT EXISTS dm_control (
  code        text PRIMARY KEY,
  name        text NOT NULL,
  assertion   text NOT NULL,     -- what must be true
  rationale   text NOT NULL,     -- why a comptroller cares
  authority   text,              -- FMR / OMB / USSGL citation where one applies
  severity    text NOT NULL CHECK (severity IN ('critical','high','moderate')),
  sort_order  int NOT NULL DEFAULT 100
);

CREATE TABLE IF NOT EXISTS dm_control_result (
  id           bigserial PRIMARY KEY,
  control_code text NOT NULL REFERENCES dm_control(code) ON DELETE CASCADE,
  load_id      bigint REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year  int,
  status       text NOT NULL CHECK (status IN ('pass','fail','warn','not_applicable')),
  observed     numeric(24,4),
  expected     numeric(24,4),
  tolerance    numeric(24,4),
  variance_pct numeric(12,6),
  message      text NOT NULL,
  run_at       timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS dm_control_result_idx ON dm_control_result (control_code, fiscal_year, run_at DESC);

-- ------------------------------------------------------------- definitions --
-- Sourced from the curated DoD-FM wiki; every term carries its authority.
CREATE TABLE IF NOT EXISTS dm_definition (
  slug          text PRIMARY KEY,
  term          text NOT NULL,
  definition    text NOT NULL,
  why_it_matters text,
  key_rules     text,
  authorities   text[] NOT NULL DEFAULT '{}',
  related       text[] NOT NULL DEFAULT '{}',
  source_file   text NOT NULL,
  last_verified date,
  topic         text,
  load_id       bigint REFERENCES dm_load(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS dm_definition_term_idx ON dm_definition USING gin (to_tsvector('english', term || ' ' || definition));

-- --------------------------------------------------- execution chain (SBR) --
-- File A, Statement of Budgetary Resources, TAS grain, rolled to FY x scope.
-- scope: 'DOW' = agency codes 097/021/017/057; 'ALL' = every code in the file;
-- or a single agency code. The distinction is the point: the previous build
-- summed all five codes (including 011, Executive Office of the President)
-- and labelled the result "agency 097 = DoD".
CREATE TABLE IF NOT EXISTS dm_sbr_fy (
  id                        bigserial PRIMARY KEY,
  load_id                   bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year               int  NOT NULL,
  scope                     text NOT NULL,
  scope_label               text NOT NULL,
  submission_period         text,
  is_partial_year           boolean NOT NULL DEFAULT false,
  tas_count                 int NOT NULL DEFAULT 0,
  ba_appropriated           numeric(20,2) NOT NULL DEFAULT 0,
  unobligated_bf            numeric(20,2) NOT NULL DEFAULT 0,
  adjustments_to_unob_bf    numeric(20,2) NOT NULL DEFAULT 0,
  borrowing_authority       numeric(20,2) NOT NULL DEFAULT 0,
  contract_authority        numeric(20,2) NOT NULL DEFAULT 0,
  spending_auth_offsetting  numeric(20,2) NOT NULL DEFAULT 0,
  other_budgetary_resources numeric(20,2) NOT NULL DEFAULT 0,
  total_budgetary_resources numeric(20,2) NOT NULL DEFAULT 0,
  obligations_incurred      numeric(20,2) NOT NULL DEFAULT 0,
  deobligations             numeric(20,2) NOT NULL DEFAULT 0,
  unobligated_balance       numeric(20,2) NOT NULL DEFAULT 0,
  gross_outlays             numeric(20,2) NOT NULL DEFAULT 0,
  UNIQUE (load_id, fiscal_year, scope)
);

-- Component / budget-function / account cuts of the same File A extract.
CREATE TABLE IF NOT EXISTS dm_sbr_dim (
  id           bigserial PRIMARY KEY,
  load_id      bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year  int  NOT NULL,
  scope        text NOT NULL,
  dimension    text NOT NULL,   -- agency | budget_function | federal_account | tas
  dim_key      text NOT NULL,
  dim_label    text NOT NULL,
  total_budgetary_resources numeric(20,2) NOT NULL DEFAULT 0,
  obligations_incurred      numeric(20,2) NOT NULL DEFAULT 0,
  unobligated_balance       numeric(20,2) NOT NULL DEFAULT 0,
  gross_outlays             numeric(20,2) NOT NULL DEFAULT 0,
  rank_in_dim  int
);
CREATE INDEX IF NOT EXISTS dm_sbr_dim_idx ON dm_sbr_dim (load_id, fiscal_year, scope, dimension, rank_in_dim);

-- ------------------------------------------- obligation composition (File B) --
-- USSGL undelivered vs delivered orders, and object class. This is where the
-- obligation-to-outlay pipeline becomes visible.
CREATE TABLE IF NOT EXISTS dm_obligation_stage (
  id                 bigserial PRIMARY KEY,
  load_id            bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year        int NOT NULL,
  scope              text NOT NULL,
  obligations_incurred        numeric(20,2) NOT NULL DEFAULT 0,
  undelivered_orders_unpaid   numeric(20,2) NOT NULL DEFAULT 0,
  delivered_orders_unpaid     numeric(20,2) NOT NULL DEFAULT 0,
  gross_outlays               numeric(20,2) NOT NULL DEFAULT 0,
  deobligations               numeric(20,2) NOT NULL DEFAULT 0,
  UNIQUE (load_id, fiscal_year, scope)
);

CREATE TABLE IF NOT EXISTS dm_object_class (
  id                bigserial PRIMARY KEY,
  load_id           bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year       int NOT NULL,
  scope             text NOT NULL,
  object_class_code text NOT NULL,
  object_class_name text NOT NULL,
  major_class       text NOT NULL,   -- Personnel | Contractual services | Equipment | Grants/benefits | Other
  obligations       numeric(20,2) NOT NULL DEFAULT 0,
  rank_in_fy        int
);
CREATE INDEX IF NOT EXISTS dm_object_class_idx ON dm_object_class (load_id, fiscal_year, scope, rank_in_fy);

-- ------------------------------------------------------- contract awards ----
CREATE TABLE IF NOT EXISTS dm_award_fy (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  vintage       date NOT NULL,
  fiscal_year   int NOT NULL,
  obligation    numeric(20,2) NOT NULL DEFAULT 0,
  action_count  bigint NOT NULL DEFAULT 0,
  is_partial_year boolean NOT NULL DEFAULT false,
  UNIQUE (load_id, vintage, fiscal_year)
);

CREATE TABLE IF NOT EXISTS dm_award_dim (
  id           bigserial PRIMARY KEY,
  load_id      bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year  int NOT NULL,
  dimension    text NOT NULL,  -- set_aside | extent_competed | pricing | naics | psc | recipient | sub_agency | state
  dim_key      text NOT NULL,
  dim_label    text NOT NULL,
  obligation   numeric(20,2) NOT NULL DEFAULT 0,
  action_count bigint NOT NULL DEFAULT 0,
  rank_in_dim  int
);
CREATE INDEX IF NOT EXISTS dm_award_dim_idx ON dm_award_dim (load_id, fiscal_year, dimension, rank_in_dim);

-- Vintage drift: the evidence that closed fiscal years still move.
CREATE TABLE IF NOT EXISTS dm_vintage_drift (
  id             bigserial PRIMARY KEY,
  load_id        bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year    int NOT NULL,
  vintage_from   date NOT NULL,
  vintage_to     date NOT NULL,
  obligation_from numeric(20,2) NOT NULL,
  obligation_to   numeric(20,2) NOT NULL,
  obligation_delta numeric(20,2) NOT NULL,
  actions_from    bigint NOT NULL,
  actions_to      bigint NOT NULL,
  action_delta    bigint NOT NULL,
  year_closed     boolean NOT NULL,
  UNIQUE (load_id, fiscal_year, vintage_from, vintage_to)
);

-- --------------------------------------------------------- assistance -------
-- DoD financial-assistance transactions (cooperative agreements, project
-- grants, direct payments). Separate warehouse tree from contracts; not
-- account-linked, not reconciled against anything. See dm_dataset for scope.
CREATE TABLE IF NOT EXISTS dm_assistance_fy (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  vintage       date NOT NULL,
  fiscal_year   int NOT NULL,
  obligation    numeric(20,2) NOT NULL DEFAULT 0,
  action_count  bigint NOT NULL DEFAULT 0,
  is_partial_year boolean NOT NULL DEFAULT false,
  UNIQUE (load_id, vintage, fiscal_year)
);

CREATE TABLE IF NOT EXISTS dm_assistance_dim (
  id           bigserial PRIMARY KEY,
  load_id      bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year  int NOT NULL,
  dimension    text NOT NULL,  -- assistance_type | sub_agency | recipient | cfda | state
  dim_key      text NOT NULL,
  dim_label    text NOT NULL,
  obligation   numeric(20,2) NOT NULL DEFAULT 0,
  action_count bigint NOT NULL DEFAULT 0,
  rank_in_dim  int
);
CREATE INDEX IF NOT EXISTS dm_assistance_dim_idx ON dm_assistance_dim (load_id, fiscal_year, dimension, rank_in_dim);

CREATE TABLE IF NOT EXISTS dm_assistance_vintage_drift (
  id             bigserial PRIMARY KEY,
  load_id        bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year    int NOT NULL,
  vintage_from   date NOT NULL,
  vintage_to     date NOT NULL,
  obligation_from numeric(20,2) NOT NULL,
  obligation_to   numeric(20,2) NOT NULL,
  obligation_delta numeric(20,2) NOT NULL,
  actions_from    bigint NOT NULL,
  actions_to      bigint NOT NULL,
  action_delta    bigint NOT NULL,
  year_closed     boolean NOT NULL,
  UNIQUE (load_id, fiscal_year, vintage_from, vintage_to)
);

-- --------------------------------------------------------- reconciliation ---
-- Award files (FPDS federal_action_obligation) vs File C (account-linked
-- transaction_obligated_amount). Two reporting chains, not two measurements of
-- one thing: the ratio is a LINKAGE indicator, never an error estimate.
-- ------------------------------------------------------------------ program --
-- The only cut on this site keyed to a BUDGET LINE rather than to an account.
-- dm_program_fy carries traceable_obligation alongside obligation because a
-- program obligation total without its account-traceable share reads as
-- reconciled when it is not; PROG-03 asserts the two travel together.
CREATE TABLE IF NOT EXISTS dm_program_dim (
  id                 bigserial PRIMARY KEY,
  load_id            bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  program_code       text NOT NULL,
  program_name       text NOT NULL,
  total_obligation   numeric(20,2) NOT NULL DEFAULT 0,
  first_fiscal_year  int NOT NULL,
  last_fiscal_year   int NOT NULL,
  is_featured        boolean NOT NULL DEFAULT false,
  rank_by_obligation int,
  UNIQUE (load_id, program_code)
);

-- Program-dimension coverage of the contract file as a whole. FPDS records
-- "no acquisition program" as code 000 / description NONE, not as a null, so
-- this is the honest denominator: how much of the file is program-attributable
-- at all. Roughly three quarters of DoD contract dollars are not.
CREATE TABLE IF NOT EXISTS dm_program_coverage (
  id                      bigserial PRIMARY KEY,
  load_id                 bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  vintage                 date NOT NULL,
  fiscal_year             int NOT NULL,
  total_obligation        numeric(20,2) NOT NULL DEFAULT 0,
  total_actions           bigint NOT NULL DEFAULT 0,
  attributed_obligation   numeric(20,2) NOT NULL DEFAULT 0,
  attributed_actions      bigint NOT NULL DEFAULT 0,
  unattributed_obligation numeric(20,2) NOT NULL DEFAULT 0,
  unattributed_actions    bigint NOT NULL DEFAULT 0,
  attributed_pct          numeric(9,4) NOT NULL DEFAULT 0,
  program_count           int NOT NULL DEFAULT 0,
  is_partial_year         boolean NOT NULL DEFAULT false,
  UNIQUE (load_id, fiscal_year)
);

CREATE TABLE IF NOT EXISTS dm_program_fy (
  id                      bigserial PRIMARY KEY,
  load_id                 bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  vintage                 date NOT NULL,
  program_code            text NOT NULL,
  fiscal_year             int NOT NULL,
  obligation              numeric(20,2) NOT NULL DEFAULT 0,
  traceable_obligation    numeric(20,2) NOT NULL DEFAULT 0,
  untraceable_obligation  numeric(20,2) NOT NULL DEFAULT 0,
  traceable_pct           numeric(9,4) NOT NULL DEFAULT 0,
  action_count            bigint NOT NULL DEFAULT 0,
  award_count             bigint NOT NULL DEFAULT 0,
  top5_obligation         numeric(20,2) NOT NULL DEFAULT 0,
  top5_pct                numeric(9,4) NOT NULL DEFAULT 0,
  late_quarter_obligation numeric(20,2) NOT NULL DEFAULT 0,
  late_quarter_pct        numeric(9,4) NOT NULL DEFAULT 0,
  is_partial_year         boolean NOT NULL DEFAULT false,
  UNIQUE (load_id, program_code, fiscal_year)
);
CREATE INDEX IF NOT EXISTS dm_program_fy_idx ON dm_program_fy (load_id, program_code, fiscal_year);

CREATE TABLE IF NOT EXISTS dm_program_dim_fy (
  id           bigserial PRIMARY KEY,
  load_id      bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  program_code text NOT NULL,
  fiscal_year  int NOT NULL,
  dimension    text NOT NULL,  -- recipient | extent_competed | pricing | psc | awarding_office | sub_agency
  dim_key      text NOT NULL,
  dim_label    text NOT NULL,
  obligation   numeric(20,2) NOT NULL DEFAULT 0,
  action_count bigint NOT NULL DEFAULT 0,
  rank_in_dim  int
);
CREATE INDEX IF NOT EXISTS dm_program_dim_fy_idx
  ON dm_program_dim_fy (load_id, program_code, fiscal_year, dimension, rank_in_dim);

-- Contract-level concentration. Aggregated by PIID rather than by modification,
-- because the concentration this page reports lives at the contract level.
CREATE TABLE IF NOT EXISTS dm_program_award (
  id                 bigserial PRIMARY KEY,
  load_id            bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  program_code       text NOT NULL,
  fiscal_year        int NOT NULL,
  award_id_piid      text NOT NULL,
  recipient_name     text NOT NULL,
  obligation         numeric(20,2) NOT NULL DEFAULT 0,
  action_count       bigint NOT NULL DEFAULT 0,
  share_of_fy_pct    numeric(9,4) NOT NULL DEFAULT 0,
  has_account_link   boolean NOT NULL DEFAULT false,
  largest_action_date date,
  description        text,
  rank_in_fy         int
);
CREATE INDEX IF NOT EXISTS dm_program_award_idx
  ON dm_program_award (load_id, program_code, fiscal_year, rank_in_fy);

-- The exact set of accounts NAMED on an action. The obligation is not split
-- across them and must never be summed by account -- PROG-02 asserts that.
CREATE TABLE IF NOT EXISTS dm_program_account (
  id                   bigserial PRIMARY KEY,
  load_id              bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  program_code         text NOT NULL,
  fiscal_year          int NOT NULL,
  account_set          text NOT NULL,   -- ';'-separated federal account symbols
  account_count        int NOT NULL DEFAULT 0,
  obligation           numeric(20,2) NOT NULL DEFAULT 0,
  action_count         bigint NOT NULL DEFAULT 0,
  out_of_scope_accounts text[],         -- e.g. 011-8242, FMS trust -- disclosed, not dropped
  has_out_of_scope     boolean NOT NULL DEFAULT false,
  rank_in_fy           int
);
CREATE INDEX IF NOT EXISTS dm_program_account_idx
  ON dm_program_account (load_id, program_code, fiscal_year, rank_in_fy);

CREATE TABLE IF NOT EXISTS dm_program_filec (
  id                bigserial PRIMARY KEY,
  load_id           bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  program_code      text NOT NULL,
  fiscal_year       int NOT NULL,
  filec_obligation  numeric(20,2) NOT NULL DEFAULT 0,
  filec_rows        bigint NOT NULL DEFAULT 0,
  filec_awards      bigint NOT NULL DEFAULT 0,
  award_obligation  numeric(20,2) NOT NULL DEFAULT 0,
  linkage_pct       numeric(12,4) NOT NULL DEFAULT 0,
  submission_period text,
  is_partial_year   boolean NOT NULL DEFAULT false,
  UNIQUE (load_id, program_code, fiscal_year)
);

CREATE TABLE IF NOT EXISTS dm_reconciliation (
  id                  bigserial PRIMARY KEY,
  load_id             bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year         int NOT NULL,
  award_obligation    numeric(20,2) NOT NULL,
  award_actions       bigint NOT NULL,
  filec_obligation    numeric(20,2) NOT NULL,
  filec_rows          bigint NOT NULL,
  filec_awards        bigint NOT NULL DEFAULT 0,
  linkage_pct         numeric(9,4) NOT NULL,
  unlinked_obligation numeric(20,2) NOT NULL,
  -- File C is a monthly CUMULATIVE snapshot. These three columns record which
  -- single snapshot the row was built from, how many we hold, and the row count
  -- of each — so a truncated period download is visible rather than summed in.
  submission_period   text,
  periods_available   int,
  period_row_counts   text,
  is_partial_year     boolean NOT NULL DEFAULT false,
  UNIQUE (load_id, fiscal_year)
);

-- ------------------------------------------------ budget exhibits (the -1s) --
-- The President's Budget P-1, P-1R and R-1 exhibits are the only source here
-- that is keyed on a BUDGET LINE rather than on a Treasury account, which makes
-- them the spine every other table hangs from: a line item is what Congress
-- appropriates against, what a program office executes, and what a contract is
-- eventually written for.
--
-- THE GRAIN IS (pb_year, fiscal_year) AND IT IS NEVER COLLAPSED. Each PB book
-- restates three fiscal years in three different roles -- FY(pb-2) actuals,
-- FY(pb-1) enacted, FY(pb) request -- so one fiscal year appears in three
-- successive books with three different numbers. Averaging or de-duplicating
-- those would destroy the restatement history, which is the single most useful
-- thing these exhibits carry: it is where a request becoming an enactment
-- becoming an actual can actually be watched. EXH-01 asserts the diagonal
-- survives the load; EXH-02 asserts the roles are assigned from the book year
-- and not guessed.
--
-- MEMO ROWS ARE KEPT AND FLAGGED, NEVER SUMMED. The whole P-1R exhibit is
-- National Guard and Reserve equipment already counted inside the P-1 lines,
-- and R-1 rows marked Include-in-TOA = N are outside total obligation
-- authority. Both are retained so their absence from a total is explainable,
-- and every query filters is_memo = false by default. EXH-03 asserts no
-- unflagged row carries a memo cost type.

CREATE TABLE IF NOT EXISTS dm_exhibit_line (
  id                    bigserial PRIMARY KEY,
  load_id               bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  pb_year               int  NOT NULL,   -- which book this was read from
  exhibit               text NOT NULL,   -- p1 | p1r | r1
  account               text NOT NULL,   -- exhibit symbol, e.g. 1506N
  account_main          text,            -- 1506
  treasury_agency       text,            -- 017, derived from the organisation letter
  treasury_account      text,            -- 017-1506, the key the execution files use
  account_title         text,
  organization          text,
  budget_activity       text,
  budget_activity_title text,
  bsa                   text,
  bsa_title             text,
  line_number           text,
  bli                   text NOT NULL,   -- budget line item / program element
  bli_title             text NOT NULL,
  cost_type             text,            -- A | AP CY | Less: AP PY | ...
  cost_type_title       text,
  is_memo               boolean NOT NULL DEFAULT false,
  fiscal_year           int  NOT NULL,   -- which year this row describes
  fy_role               text NOT NULL,   -- prior_actual | enacted | request | other
  amount_k              numeric(20,3) NOT NULL DEFAULT 0,  -- thousands of dollars
  quantity              numeric(16,3) NOT NULL DEFAULT 0,
  total_column          text,            -- the exhibit column this figure came from
  total_basis           text NOT NULL,   -- total_column | sole_column | sum_of_components
  component_count       int  NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS dm_exhibit_line_idx
  ON dm_exhibit_line (load_id, exhibit, account, bli, pb_year, fiscal_year);

-- The same lines rolled up over cost type: one amount per budget line per book
-- per fiscal year. This is what the restatement matrix on /program reads.
CREATE TABLE IF NOT EXISTS dm_exhibit_program_fy (
  id                    bigserial PRIMARY KEY,
  load_id               bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  account               text NOT NULL,
  treasury_account      text,
  exhibit               text NOT NULL,
  bli                   text NOT NULL,
  pb_year               int  NOT NULL,
  fiscal_year           int  NOT NULL,
  fy_role               text NOT NULL,
  bli_title             text NOT NULL,
  organization          text,
  account_title         text,
  budget_activity       text,
  budget_activity_title text,
  is_memo               boolean NOT NULL DEFAULT false,
  amount_k              numeric(20,3) NOT NULL DEFAULT 0,
  quantity              numeric(16,3) NOT NULL DEFAULT 0,
  cost_type_count       int  NOT NULL DEFAULT 0,
  total_basis           text NOT NULL,
  UNIQUE (load_id, exhibit, account, bli, pb_year, fiscal_year, is_memo)
);
CREATE INDEX IF NOT EXISTS dm_exhibit_program_fy_year_idx
  ON dm_exhibit_program_fy (load_id, fiscal_year, fy_role, is_memo);

-- One row per budget line across every book we hold: the roster.
CREATE TABLE IF NOT EXISTS dm_exhibit_program (
  id                    bigserial PRIMARY KEY,
  load_id               bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  account               text NOT NULL,
  treasury_account      text,
  exhibit               text NOT NULL,
  bli                   text NOT NULL,
  component             text,            -- derived from the account symbol, not the drifting Organization column
  program_name          text NOT NULL,   -- the title as of the newest book
  latest_pb             int  NOT NULL,
  organization          text,
  account_title         text,
  budget_activity_title text,
  is_memo               boolean NOT NULL DEFAULT false,
  first_fiscal_year     int  NOT NULL,
  last_fiscal_year      int  NOT NULL,
  latest_request_k      numeric(20,3) NOT NULL DEFAULT 0,
  latest_request_pb     int,             -- the newest book that actually contains a request
  lifetime_amount_k     numeric(20,3) NOT NULL DEFAULT 0,
  pb_year_count         int  NOT NULL DEFAULT 0,
  slug                  text NOT NULL,
  in_weapons_book       boolean NOT NULL DEFAULT false,
  UNIQUE (load_id, exhibit, account, bli)
);
CREATE INDEX IF NOT EXISTS dm_exhibit_program_search_idx
  ON dm_exhibit_program (load_id, is_memo, latest_request_k DESC);

-- Program Acquisition Cost by Weapon System, one PDF per PB year. This is the
-- Department's own answer to "which of these lines is a major program", so it
-- is carried as its own roster rather than folded into a flag we invented.
CREATE TABLE IF NOT EXISTS dm_weapon_system (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  pb_year       int  NOT NULL,
  program_name  text NOT NULL,
  category      text,
  page_no       text,
  UNIQUE (load_id, pb_year, program_name, page_no)
);

-- The weapons book names systems; the exhibits name budget lines; nothing in
-- either source carries the other's key. Every link therefore records HOW it
-- was made and on WHAT evidence, so a reader can reject one match without
-- having to distrust the rest. match_method 'designator' means both names carry
-- the same type designator (F-35, DDG 51); 'phrase' means three or more shared
-- significant words with no designator on either side to contradict.
CREATE TABLE IF NOT EXISTS dm_exhibit_weapon_link (
  id              bigserial PRIMARY KEY,
  load_id         bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  account         text NOT NULL,
  exhibit         text NOT NULL,
  bli             text NOT NULL,
  pb_year         int  NOT NULL,
  weapon_program  text NOT NULL,
  weapon_category text,
  weapon_page     text,
  match_method    text NOT NULL,   -- designator | phrase
  match_evidence  text NOT NULL,   -- the token or words the match rests on
  UNIQUE (load_id, exhibit, account, bli, pb_year, weapon_program)
);
CREATE INDEX IF NOT EXISTS dm_exhibit_weapon_link_idx
  ON dm_exhibit_weapon_link (load_id, exhibit, account, bli);


-- The weapons book's own cost table for each system: the SAME money the -1
-- exhibits itemise line by line, but totalled by the Department against the
-- system rather than against a budget line, split by appropriation and service
-- with quantities, for the three fiscal years each book restates.
--
-- This is the only source here that states what a whole programme costs, and it
-- is the only published answer to what that total covers: several pages carry a
-- footnote -- "Includes Modification Program and Spares" -- which is kept in
-- coverage_note beside every row it applies to, because a programme total whose
-- scope is unstated cannot be compared with anything.
--
-- The book changes shape between eras exactly as the -1 books do (Base/OCO in
-- PB2020-21, Discretionary/Mandatory in PB2026), so total_basis records which
-- of the two column rules produced the figure, the same way dm_exhibit_line
-- does. row_kind separates what may be added from what may not:
--   detail       -- one service under one appropriation
--   subtotal     -- the book's own subtotal for that appropriation
--   total        -- the book's own total for the system
--   block_check  -- NOT published by the book. The sum of the appropriation
--                   blocks as extracted, carried so WBC-01 can assert the page
--                   foots without the page's own total being compared to itself.
-- Summing across row_kind double counts. Every query names the one it wants.
CREATE TABLE IF NOT EXISTS dm_weapon_system_cost (
  id              bigserial PRIMARY KEY,
  load_id         bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  pb_year         int  NOT NULL,
  program_name    text NOT NULL,
  page_no         text,
  appropriation   text,            -- RDT&E | Procurement | Mods | ... as printed
  service         text,            -- USN/USMC | USAF | SOCOM | ... as printed
  row_kind        text NOT NULL,   -- detail | subtotal | total | block_check
  fiscal_year     int  NOT NULL,
  fy_role         text NOT NULL,   -- prior_actual | enacted | request | other
  amount_m        numeric(16,3),   -- MILLIONS of dollars, as printed
  quantity        numeric(16,3),
  total_basis     text NOT NULL,
  component_count int  NOT NULL DEFAULT 0,
  coverage_note   text             -- the page's own footnote on what is included
);
CREATE INDEX IF NOT EXISTS dm_weapon_system_cost_idx
  ON dm_weapon_system_cost (load_id, program_name, pb_year, fiscal_year);
CREATE INDEX IF NOT EXISTS dm_weapon_system_cost_kind_idx
  ON dm_weapon_system_cost (load_id, row_kind, fy_role);

-- The abbreviations the weapons book expands into a system's own name, which is
-- the only published source for the shorthand people actually type: JSF, FLRAA,
-- JLTV, SDB. Every row carries the sentence the expansion was read from, so an
-- alias can be rejected one at a time. Nothing is matched on a bare acronym
-- appearing near a system: the expansion has to share two or more significant
-- words with the system's name, the same evidence test the weapon crosswalk
-- uses. This table is a SEARCH aid and nothing else -- no figure is ever
-- aggregated through it, and it is never presented as a Department mapping.
CREATE TABLE IF NOT EXISTS dm_weapon_alias (
  id              bigserial PRIMARY KEY,
  load_id         bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  alias           text NOT NULL,
  alias_norm      text NOT NULL,   -- case, spacing and punctuation removed
  weapon_program  text NOT NULL,
  pb_year         int  NOT NULL,
  designator_norm text,            -- the type designators in the expanded name
  linked_lines    int  NOT NULL DEFAULT 0,
  match_method    text NOT NULL,   -- book_parenthetical | name_parenthetical
  match_evidence  text NOT NULL,
  UNIQUE (load_id, alias_norm, weapon_program)
);
CREATE INDEX IF NOT EXISTS dm_weapon_alias_idx ON dm_weapon_alias (load_id, alias_norm);

-- The one external check on the exhibit extract. The weapons book states the
-- same request the -1 books itemise, totalled by the Department itself, so a
-- disagreement means the extract is wrong rather than that the sources differ.
CREATE TABLE IF NOT EXISTS dm_exhibit_tieout (
  id           bigserial PRIMARY KEY,
  load_id      bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  pb_year      int  NOT NULL,
  measure      text NOT NULL,          -- investment | procurement | rdte
  exhibit      text,                   -- p1 | r1, null for the combined figure
  published_b  numeric(12,3) NOT NULL, -- billions of dollars, as printed
  citation     text NOT NULL,
  UNIQUE (load_id, pb_year, measure)
);

-- Budget line -> FPDS acquisition program code. Derived, never published as a
-- Department mapping: every row records the evidence the link rests on, and an
-- ambiguous designator produces no row at all rather than a guess.
CREATE TABLE IF NOT EXISTS dm_exhibit_program_link (
  id               bigserial PRIMARY KEY,
  load_id          bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  exhibit          text NOT NULL,
  account          text NOT NULL,
  bli              text NOT NULL,
  treasury_account text,
  bli_title        text NOT NULL,
  program_code     text NOT NULL,
  program_name     text NOT NULL,
  is_featured      boolean NOT NULL DEFAULT false,
  match_method     text NOT NULL,   -- designator | exact_name
  match_evidence   text NOT NULL,
  UNIQUE (load_id, exhibit, account, bli, program_code)
);
CREATE INDEX IF NOT EXISTS dm_exhibit_program_link_idx
  ON dm_exhibit_program_link (load_id, exhibit, account, bli);

-- ---------------------------------------------------------------- upgrades --
-- Everything above is CREATE TABLE IF NOT EXISTS, which is exactly right for a
-- fresh database and silently wrong for one that already holds the table: a
-- column added later never arrives, and nothing says so until the load fails on
-- an INSERT several tables in, having already done the work. Neon hit this on
-- dm_reconciliation the first time the File C correction reached it.
--
-- So every column added to a table that already shipped gets an idempotent
-- ALTER here, and they are KEPT rather than squashed once "everyone" has run
-- them -- a database that has not been loaded since before the change is
-- precisely the database that still needs them. New tables need no entry;
-- CREATE TABLE IF NOT EXISTS handles those on its own.
--
-- A column added this way must be nullable or carry a DEFAULT, because the
-- table it is being added to is not empty.

-- 2026-09-08 -- File C is a monthly CUMULATIVE snapshot, so a row has to record
-- which single submission period it was built from. Without these the published
-- linkage figure summed four overlapping restatements of the same year.
ALTER TABLE dm_reconciliation ADD COLUMN IF NOT EXISTS submission_period text;
ALTER TABLE dm_reconciliation ADD COLUMN IF NOT EXISTS periods_available int;
ALTER TABLE dm_reconciliation ADD COLUMN IF NOT EXISTS period_row_counts text;


-- 2026-09-09 -- the roster carries the two published taxonomies over a budget
-- line and the class of appropriation it sits in, so /program can be filtered
-- and sorted by them. All five are restatements of columns the exhibits already
-- publish; the only derived one is `appropriation`, which picks a single
-- spelling per Treasury account because the books write the same account four
-- ways. search_norm is the same line with case, spacing and punctuation removed,
-- which is what makes "f35" find "F-35" without a fuzzy matcher guessing.
ALTER TABLE dm_exhibit_program ADD COLUMN IF NOT EXISTS budget_activity text;
ALTER TABLE dm_exhibit_program ADD COLUMN IF NOT EXISTS bsa text;
ALTER TABLE dm_exhibit_program ADD COLUMN IF NOT EXISTS bsa_title text;
ALTER TABLE dm_exhibit_program ADD COLUMN IF NOT EXISTS fund_type text;
ALTER TABLE dm_exhibit_program ADD COLUMN IF NOT EXISTS appropriation text;
ALTER TABLE dm_exhibit_program ADD COLUMN IF NOT EXISTS weapon_category text;
ALTER TABLE dm_exhibit_program ADD COLUMN IF NOT EXISTS weapon_program text;
ALTER TABLE dm_exhibit_program ADD COLUMN IF NOT EXISTS search_norm text;
-- A line item is not confined to one budget activity: PB2027 line ATA000 sits
-- under Tactical Forces for its airframes and under Aircraft Spares and Repair
-- Parts for its spares. The activity shown is the one carrying the most money
-- in the newest book; this says how many the line actually spans.
ALTER TABLE dm_exhibit_program ADD COLUMN IF NOT EXISTS activity_count int;
CREATE INDEX IF NOT EXISTS dm_exhibit_program_norm_idx
  ON dm_exhibit_program (load_id, search_norm text_pattern_ops);

-- 2026-09-09 -- the weapons book names a prime contractor on every system page
-- and, on some, states what the system's total covers.
ALTER TABLE dm_weapon_system ADD COLUMN IF NOT EXISTS prime_contractor text;
ALTER TABLE dm_weapon_system ADD COLUMN IF NOT EXISTS coverage_note text;


-- Every File C submission period held for a fiscal year, not only the one that
-- is published. This table exists because the published linkage figure is the
-- product of a CHOICE, and the choice moves the answer by a factor of eight.
--
-- File C is a per-submission snapshot of the award-to-account linkage. The
-- warehouse holds four of them per fiscal year -- periods 3, 6, 9 and 12; the
-- other seven carry fewer than thirty rows -- and the extract publishes the one
-- with the most rows, on the reasoning that it is the most complete copy held.
-- That is a defensible rule and it is still a rule: reading FY2022 at period 3
-- gives 1.4% linkage and at period 12 gives 11.6%, from the same warehouse, for
-- the same year. Neither is wrong. What is wrong is comparing one year's period
-- 6 with another's period 12 and calling the difference a trend.
--
-- So the whole series is loaded, the published row is flagged `is_chosen`, and
-- no page may render the headline figure without the alternatives beside it.
CREATE TABLE IF NOT EXISTS dm_filec_period (
  id                bigserial PRIMARY KEY,
  load_id           bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year       int  NOT NULL,
  submission_period text NOT NULL,   -- FY2024P06 as the source writes it
  period_no         int,             -- 6
  obligation        numeric(20,2) NOT NULL DEFAULT 0,
  filec_rows        bigint NOT NULL DEFAULT 0,
  filec_awards      bigint NOT NULL DEFAULT 0,
  award_obligation  numeric(20,2) NOT NULL DEFAULT 0,  -- the FPDS full-year denominator
  is_chosen         boolean NOT NULL DEFAULT false,
  UNIQUE (load_id, fiscal_year, submission_period)
);
CREATE INDEX IF NOT EXISTS dm_filec_period_idx
  ON dm_filec_period (load_id, fiscal_year, period_no);


-- ------------------------------------------------ the field-level catalogue --
-- What each source actually carries, column by column, with real values.
--
-- A join can only be understood at the level of the columns it is made from, so
-- this table is the evidence behind every seam on /linkage. It also records
-- which columns the site READS: File C carries ninety-one columns and this site
-- reads five, and a reader is entitled to see what was available and not used
-- rather than only what was used.
--
-- populated_pct and the sample values are measured on the first batch of rows
-- rather than the whole file, and rows_scanned says how many. A parquet row
-- group in these files is the whole file, so a full profile of ninety columns
-- costs more memory than the extract host has.
CREATE TABLE IF NOT EXISTS dm_source_field (
  id              bigserial PRIMARY KEY,
  load_id         bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  source_key      text NOT NULL,   -- file_a | file_b | file_c_contracts | contracts
  source_label    text NOT NULL,
  fiscal_year     int,
  field_name      text NOT NULL,
  field_kind      text,            -- text | integer | number | date | boolean
  rows_scanned    bigint NOT NULL DEFAULT 0,
  populated_pct   numeric(6,2),
  distinct_count  bigint,
  sample_values   text,            -- three real values, most common first
  is_read         boolean NOT NULL DEFAULT false,
  note            text,
  UNIQUE (load_id, source_key, fiscal_year, field_name)
);
CREATE INDEX IF NOT EXISTS dm_source_field_idx ON dm_source_field (load_id, source_key, field_name);

-- Real records that demonstrate a break. A gap asserted in prose is an opinion;
-- a gap shown as the record that fails to join is a fact. Every row here is
-- quoted from the source with no editing beyond selecting which columns to show.
CREATE TABLE IF NOT EXISTS dm_join_sample (
  id           bigserial PRIMARY KEY,
  load_id      bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  seam_key     text NOT NULL,
  fiscal_year  int,
  verdict      text NOT NULL,      -- a short label for what this record shows
  why          text NOT NULL,
  record       text NOT NULL       -- the quoted record, as JSON
);
CREATE INDEX IF NOT EXISTS dm_join_sample_idx ON dm_join_sample (load_id, seam_key);

-- The Standard Line of Accounting: the minimum set of SFIS data elements the
-- Department requires to be exchanged for any business event with an accounting
-- impact, from the initial commitment through to disbursement.
--
-- It is carried here because it answers the question the seams raise. The joins
-- this site cannot make are, for the most part, joins these elements were
-- defined to make possible -- element 12 is Budget Line Item, which is exactly
-- the key missing between the budget books and the contract file. Publishing the
-- standard beside the coverage turns "these files do not join" into "these files
-- do not carry the elements that would join them", which is a different and more
-- actionable statement.
--
-- candidate_fields lists the column names in the published data that would
-- satisfy the element; coverage is computed against dm_source_field rather than
-- asserted here, so it moves when the sources move.
CREATE TABLE IF NOT EXISTS dm_sfis_element (
  id               bigserial PRIMARY KEY,
  load_id          bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  sort_order       int NOT NULL DEFAULT 100,
  element_name     text NOT NULL,
  field_length     int,
  definition       text NOT NULL,
  is_sloa          boolean NOT NULL DEFAULT true,
  candidate_fields text[],
  authority        text NOT NULL,
  UNIQUE (load_id, element_name)
);


-- Complete example records, one per source. A column profile says a field
-- exists; only a record shows what the data looks like.
CREATE TABLE IF NOT EXISTS dm_source_row (
  id           bigserial PRIMARY KEY,
  load_id      bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  source_key   text NOT NULL,
  source_label text NOT NULL,
  row_label    text NOT NULL,
  why          text NOT NULL,
  record       text NOT NULL      -- the whole record, as JSON
);

-- One Treasury account followed through every file in chain order, so the step
-- where the key disappears can be SEEN rather than described. is_present is
-- false for a step the account does not reach -- which is the point of the
-- table: 017-1506 (Aircraft Procurement, Navy, where the F-35 lines sit) is
-- reported in File A with billions of obligations against it and has no row in
-- File C at all, so there is nothing for an award to join to.
CREATE TABLE IF NOT EXISTS dm_trace_row (
  id           bigserial PRIMARY KEY,
  load_id      bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  step         int NOT NULL,
  source_key   text NOT NULL,
  source_label text NOT NULL,
  key_field    text NOT NULL,
  key_value    text,
  note         text NOT NULL,
  is_present   boolean NOT NULL DEFAULT true,
  record       text NOT NULL
);
CREATE INDEX IF NOT EXISTS dm_trace_row_idx ON dm_trace_row (load_id, step);


-- ====================================================== justification books ==
-- Two halves that must never be confused.
--
-- The CORPUS tables below are extract-owned: they are replaced by every load
-- exactly like every other measure table, because they are a reading of the
-- published books.
--
-- The AUTHORING tables further down are USER-owned. They carry work a person
-- did -- a forbidden phrase they added, a draft they wrote, a version they
-- saved -- and the load transaction must never delete or replace them. They
-- therefore carry no load_id and appear in no loader COLS map. A user's lexicon
-- surviving a refresh is not a nicety; losing it would be data loss.

CREATE TABLE IF NOT EXISTS dm_jbook_exhibit (
  id             bigserial PRIMARY KEY,
  load_id        bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  slug           text NOT NULL,
  exhibit        text NOT NULL,          -- R-2 (program element) | R-2A (project)
  exhibit_title  text,
  pb_year        int  NOT NULL,
  book_date      text,
  component      text NOT NULL,
  fund_key       text NOT NULL,
  fund_label     text NOT NULL,
  appropriation_code    text,
  appropriation         text,
  budget_activity       text,
  budget_activity_title text,
  pe             text,
  pe_title       text,
  project_number text,
  project_title  text,
  r1_line        int,
  pages          int NOT NULL DEFAULT 0,
  page_of        int,
  source_file    text,
  UNIQUE (load_id, slug)
);
CREATE INDEX IF NOT EXISTS dm_jbook_exhibit_idx
  ON dm_jbook_exhibit (load_id, component, exhibit, pe);

CREATE TABLE IF NOT EXISTS dm_jbook_section (
  id                bigserial PRIMARY KEY,
  load_id           bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  slug              text NOT NULL,
  letter            text NOT NULL,
  title             text NOT NULL,
  is_table          boolean NOT NULL DEFAULT false,
  body              text NOT NULL,
  word_count        int,
  sentence_count    int,
  avg_sentence_words numeric(8,1),
  opening           text
);
CREATE INDEX IF NOT EXISTS dm_jbook_section_idx ON dm_jbook_section (load_id, slug, letter);
-- The chat retrieves passages out of these bodies on every question. Without an
-- index that is a full scan of every narrative section the site holds, per
-- request, on a serverless connection.
CREATE INDEX IF NOT EXISTS dm_jbook_section_tsv
  ON dm_jbook_section USING gin (to_tsvector('english', body));

-- The format, observed rather than asserted. The section letters SHIFT between
-- exhibit types: a project-level R-2A carries no Program Change Summary, so
-- Acquisition Strategy is section D there and section E on a program-element
-- R-2. share_pct is how often the section appears across exhibits of that type.
CREATE TABLE IF NOT EXISTS dm_jbook_skeleton (
  id             bigserial PRIMARY KEY,
  load_id        bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  exhibit        text NOT NULL,
  letter         text NOT NULL,
  title          text NOT NULL,
  is_table       boolean NOT NULL DEFAULT false,
  seen_count     int NOT NULL DEFAULT 0,
  exhibits_total int NOT NULL DEFAULT 0,
  share_pct      numeric(6,1),
  is_required    boolean NOT NULL DEFAULT false
);

-- House voice, measured. A draft can be compared with what the component
-- actually writes rather than with somebody's impression of it.
CREATE TABLE IF NOT EXISTS dm_jbook_style (
  id                 bigserial PRIMARY KEY,
  load_id            bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  component          text NOT NULL,
  fund_label         text NOT NULL,
  letter             text NOT NULL,
  title              text NOT NULL,
  sample_size        int NOT NULL DEFAULT 0,
  median_words       int,
  min_words          int,
  max_words          int,
  avg_sentence_words numeric(8,1),
  example_opening    text
);

-- ------------------------------------------------------- the book grain -----
-- Every justification book in the archive, read for its structure.
--
-- THE GRAIN IS (book_key, pb_year) AND IT IS NEVER COLLAPSED. A book identity
-- persists across President's Budgets -- `om/disaop5` is the same book in PB2012
-- and PB2027 -- and each year's edition restates its own format. Sections appear,
-- are renamed and are dropped between editions, and that drift is the one thing
-- this corpus carries that no single book does: DISA's OP-5 printed "C.
-- Reconciliation of Increases and Decreases" from PB2012 to PB2021 and has not
-- since. A GROUP BY that drops pb_year averages twenty-nine years of format
-- history into one book that was never published. JB-01 blocks a load where it
-- has happened.
--
-- Bodies are NOT held for every book: 4,600 books is several gigabytes of text
-- and none of it belongs in a page database. Historical editions contribute
-- structure and measurement only; dm_jbook_book_exemplar carries capped bodies
-- for CURRENT books alone, and the page says so rather than implying the older
-- text is available.

CREATE TABLE IF NOT EXISTS dm_jbook_book (
  id              bigserial PRIMARY KEY,
  load_id         bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  book_key        text NOT NULL,          -- fund/compressed-stem, stable across years
  fund_key        text NOT NULL,          -- om | proc | rdte | milcon | brac | ...
  fund_label      text NOT NULL,
  title           text NOT NULL,
  folder          text,
  file_names      text,                   -- every filename that resolved to this identity
  files           int NOT NULL DEFAULT 0,
  years_held      int NOT NULL DEFAULT 0,
  first_pb_year   int,
  latest_pb_year  int,
  latest_source_file text,
  latest_book_date   text,
  pages           int NOT NULL DEFAULT 0,
  sections        int NOT NULL DEFAULT 0,
  time_sections   int NOT NULL DEFAULT 0,
  exhibits        text,                   -- exhibit tags seen anywhere in the book
  has_text        boolean NOT NULL DEFAULT true,   -- false = scanned image, no text layer
  is_current      boolean NOT NULL DEFAULT false,  -- carries exemplar bodies
  sort_order      int NOT NULL DEFAULT 99,
  UNIQUE (load_id, book_key)
);
CREATE INDEX IF NOT EXISTS dm_jbook_book_idx ON dm_jbook_book (load_id, fund_key, title);

-- One edition of one book. pb_basis records whether the year came from the
-- book's own cover or from the folder it was filed in; they disagree often
-- enough that taking the folder's word for it puts a book in the wrong year of
-- its own history.
CREATE TABLE IF NOT EXISTS dm_jbook_book_year (
  id              bigserial PRIMARY KEY,
  load_id         bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  book_key        text NOT NULL,
  pb_year         int NOT NULL,
  files           int NOT NULL DEFAULT 1,
  source_file     text,
  source_rel      text,
  book_date       text,
  pb_basis        text NOT NULL DEFAULT 'folder',  -- document | folder | unknown
  pages           int NOT NULL DEFAULT 0,
  text_chars      bigint NOT NULL DEFAULT 0,
  sections        int NOT NULL DEFAULT 0,   -- section occurrences printed in this edition
  titles          int NOT NULL DEFAULT 0,   -- distinct normalised section titles (the rows below)
  words           bigint NOT NULL DEFAULT 0,
  time_hits       int NOT NULL DEFAULT 0,
  time_sections   int NOT NULL DEFAULT 0,
  exhibits        text,
  recency_weight  numeric(8,4) NOT NULL DEFAULT 1,
  is_latest       boolean NOT NULL DEFAULT false,
  has_text        boolean NOT NULL DEFAULT true,
  UNIQUE (load_id, book_key, pb_year)
);

-- The sections one edition prints, aggregated by normalised title. Repeated
-- occurrences (an R-2 book prints "A. Mission Description" once per program
-- element) are counted, not listed: occurrences carries the count.
CREATE TABLE IF NOT EXISTS dm_jbook_book_section (
  id              bigserial PRIMARY KEY,
  load_id         bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  book_key        text NOT NULL,
  pb_year         int NOT NULL,
  norm_title      text NOT NULL,
  title           text NOT NULL,
  shape           text NOT NULL,          -- letter | roman | number | label
  mark            text,                   -- A, III, 9 ... as printed
  level           int NOT NULL DEFAULT 1,
  exhibit         text,
  seq             int,
  first_page      int,
  occurrences     int NOT NULL DEFAULT 1,
  median_words    int,
  total_words     bigint,
  avg_sentence_words numeric(8,1),
  time_hits       int NOT NULL DEFAULT 0,
  money_hits      int NOT NULL DEFAULT 0,
  UNIQUE (load_id, book_key, pb_year, norm_title)
);
CREATE INDEX IF NOT EXISTS dm_jbook_book_section_idx
  ON dm_jbook_book_section (load_id, book_key, pb_year);

-- This book's own skeleton, measured across its own editions and weighted
-- towards the recent ones (half-life three years). Weighting is the point: a
-- section printed in every edition since PB2020 and never before is a current
-- requirement, and an unweighted share across twenty-nine years ranks it below
-- one that was dropped a decade ago.
CREATE TABLE IF NOT EXISTS dm_jbook_book_skeleton (
  id              bigserial PRIMARY KEY,
  load_id         bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  book_key        text NOT NULL,
  norm_title      text NOT NULL,
  title           text NOT NULL,
  shape           text NOT NULL,
  mark            text,
  level           int NOT NULL DEFAULT 1,
  exhibit         text,
  rank            int NOT NULL DEFAULT 0,
  years_seen      int NOT NULL DEFAULT 0,
  years_total     int NOT NULL DEFAULT 0,
  first_seen_pb   int,
  last_seen_pb    int,
  share_pct       numeric(6,1),
  weighted_share_pct numeric(6,1),
  is_required     boolean NOT NULL DEFAULT false,
  is_current      boolean NOT NULL DEFAULT false,  -- still printed in the newest edition
  median_words    int,
  p10_words       int,
  p90_words       int,
  avg_sentence_words numeric(8,1),
  time_share_pct  numeric(6,1),          -- share of observations carrying dated or scheduled language
  UNIQUE (load_id, book_key, norm_title)
);

-- Capped example bodies from CURRENT books only.
CREATE TABLE IF NOT EXISTS dm_jbook_book_exemplar (
  id              bigserial PRIMARY KEY,
  load_id         bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  book_key        text NOT NULL,
  pb_year         int NOT NULL,
  norm_title      text NOT NULL,
  title           text NOT NULL,
  mark            text,
  shape           text,
  source_file     text,
  page_no         int,
  exhibit         text,
  words           int,
  sentences       int,
  avg_sentence_words numeric(8,1),
  time_hits       int NOT NULL DEFAULT 0,
  money_hits      int NOT NULL DEFAULT 0,
  body            text NOT NULL
);
CREATE INDEX IF NOT EXISTS dm_jbook_book_exemplar_idx
  ON dm_jbook_book_exemplar (load_id, book_key, norm_title);
CREATE INDEX IF NOT EXISTS dm_jbook_book_exemplar_tsv
  ON dm_jbook_book_exemplar USING gin (to_tsvector('english', body));

-- ---------------------------------------------------- authoring (user-owned) --

-- Words and phrases that must not appear in a justification narrative.
--
-- The rule these encode is editorial, not statutory, and the distinction
-- matters: the FMR REQUIRES a PBD or PDM number in the internal SNaP data
-- submission that drives the change tables, and the same reference must not
-- surface in the narrative that goes to Congress, because it exposes
-- predecisional deliberation. So this table carries an authority where one
-- exists and says "component editorial standard" where it does not, rather than
-- dressing a house rule as a regulation.
--
-- Seeded rows arrive with is_seed = true and are inserted ON CONFLICT DO
-- NOTHING, so a refresh never overwrites an edit or removes a user's addition.
CREATE TABLE IF NOT EXISTS dm_jbook_lexicon (
  id          bigserial PRIMARY KEY,
  phrase      text NOT NULL,
  pattern     text,                    -- optional regex; falls back to the phrase
  severity    text NOT NULL DEFAULT 'block',   -- block | warn
  category    text NOT NULL DEFAULT 'predecisional',
  rationale   text NOT NULL,
  authority   text,
  suggestion  text,                    -- what to write instead
  is_seed     boolean NOT NULL DEFAULT false,
  is_active   boolean NOT NULL DEFAULT true,
  added_by    text,
  created_at  timestamptz NOT NULL DEFAULT now()
);
-- Uniqueness is case-insensitive, which Postgres expresses as an expression
-- index rather than a table constraint; ON CONFLICT targets the same expression.
CREATE UNIQUE INDEX IF NOT EXISTS dm_jbook_lexicon_phrase_key
  ON dm_jbook_lexicon (lower(phrase));
CREATE INDEX IF NOT EXISTS dm_jbook_lexicon_active ON dm_jbook_lexicon (is_active);

CREATE TABLE IF NOT EXISTS dm_jbook_doc (
  id             bigserial PRIMARY KEY,
  doc_key        text NOT NULL UNIQUE,
  exhibit        text NOT NULL DEFAULT 'R-2',
  pb_year        int  NOT NULL,
  component      text NOT NULL,
  fund_label     text NOT NULL,
  appropriation_code text,
  appropriation  text,
  budget_activity text,
  budget_activity_title text,
  pe             text,
  pe_title       text,
  project_number text,
  project_title  text,
  r1_line        int,
  status         text NOT NULL DEFAULT 'draft',   -- draft | review | final
  based_on_slug  text,                            -- the corpus exhibit it models
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS dm_jbook_version (
  id           bigserial PRIMARY KEY,
  doc_key      text NOT NULL REFERENCES dm_jbook_doc(doc_key) ON DELETE CASCADE,
  version_no   int  NOT NULL,
  content      jsonb NOT NULL,      -- {sections:[{letter,title,is_table,body}], cost_table:[...]}
  note         text,
  author       text,
  origin       text NOT NULL DEFAULT 'app',   -- app | import
  screen_hits  int NOT NULL DEFAULT 0,        -- forbidden phrases found when saved
  word_count   int NOT NULL DEFAULT 0,
  created_at   timestamptz NOT NULL DEFAULT now(),
  UNIQUE (doc_key, version_no)
);
CREATE INDEX IF NOT EXISTS dm_jbook_version_idx ON dm_jbook_version (doc_key, version_no DESC);

CREATE TABLE IF NOT EXISTS dm_jbook_upload (
  id           bigserial PRIMARY KEY,
  doc_key      text NOT NULL REFERENCES dm_jbook_doc(doc_key) ON DELETE CASCADE,
  name         text NOT NULL,
  kind         text NOT NULL,        -- table | text | background | structured
  content      text NOT NULL,
  row_count    int,
  created_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS dm_jbook_upload_idx ON dm_jbook_upload (doc_key);

-- --------------------------------------------------- oversight & knowledge --
CREATE TABLE IF NOT EXISTS dm_audit_posture (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year   int NOT NULL,
  metric_key    text NOT NULL,
  metric_label  text NOT NULL,
  metric_value  numeric(20,2),
  value_kind    text NOT NULL DEFAULT 'count',  -- count | dollars | percent | text
  value_text    text,
  citation      text NOT NULL,
  note          text,
  sort_order    int NOT NULL DEFAULT 100,
  UNIQUE (load_id, fiscal_year, metric_key)
);

CREATE TABLE IF NOT EXISTS dm_audit_mw_category (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year   int NOT NULL,
  rank_in_report int NOT NULL,
  category      text NOT NULL,
  citation      text NOT NULL,
  UNIQUE (load_id, fiscal_year, rank_in_report)
);

CREATE TABLE IF NOT EXISTS dm_kb_inventory (
  id           bigserial PRIMARY KEY,
  load_id      bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  collection   text NOT NULL,     -- oversight | congressional | justification | regulation
  folder       text NOT NULL,
  label        text NOT NULL,
  doc_count    int NOT NULL DEFAULT 0,
  authority_tier int,
  note         text,
  sort_order   int NOT NULL DEFAULT 100
);
CREATE INDEX IF NOT EXISTS dm_kb_inventory_idx ON dm_kb_inventory (load_id, collection, sort_order);

CREATE TABLE IF NOT EXISTS dm_justification_exhibit (
  id           bigserial PRIMARY KEY,
  load_id      bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year  int NOT NULL,
  activity     text NOT NULL,
  exhibit_count int NOT NULL DEFAULT 0,
  UNIQUE (load_id, fiscal_year, activity)
);

CREATE TABLE IF NOT EXISTS dm_hearing (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  hearing_id    text NOT NULL,
  congress      int  NOT NULL,
  chamber       text NOT NULL,
  title         text NOT NULL,
  ingest_date   date,
  defense_related boolean NOT NULL DEFAULT false,
  UNIQUE (load_id, hearing_id)
);
CREATE INDEX IF NOT EXISTS dm_hearing_idx ON dm_hearing (load_id, defense_related, congress DESC);


-- 2026-09-09 -- File B's program-activity identifier changed in FY2026 and the
-- change was not made cleanly. Through FY2025 a row is identified by
-- program_activity_code; from the FY2026 P09 submission that column is null on
-- every row and the Program Activity Reporting Key carries the identity. Where
-- an account has several PARKs the extract repeats the account's object-class
-- figure verbatim against each one instead of splitting it, so adding the rows
-- up counts the money once per PARK -- $1,652.9B Department-wide against File
-- A's $1,225.0B, 34.9% too high.
--
-- This table records the count on both sides of that so the break is published
-- rather than silently repaired. FILEB-01 asserts on it.
CREATE TABLE IF NOT EXISTS dm_fileb_grain (
  id                     bigserial PRIMARY KEY,
  load_id                bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year            int  NOT NULL,
  scope                  text NOT NULL,
  activity_key           text NOT NULL,   -- which column identifies the activity
  source_rows            int  NOT NULL DEFAULT 0,
  grain_rows             int  NOT NULL DEFAULT 0,
  replicated_groups      int  NOT NULL DEFAULT 0,
  replicated_rows        int  NOT NULL DEFAULT 0,
  obligations_as_published numeric(20,2) NOT NULL DEFAULT 0,
  obligations_at_grain     numeric(20,2) NOT NULL DEFAULT 0,
  overstatement_pct        numeric(12,4) NOT NULL DEFAULT 0,
  UNIQUE (load_id, fiscal_year, scope)
);

-- The submission period File B was read at. TIE-01's message has always said
-- File A and File B are compared "at the same submission period"; until now
-- nothing on this table could verify that claim. It can now.
ALTER TABLE dm_obligation_stage ADD COLUMN IF NOT EXISTS submission_period text;
ALTER TABLE dm_obligation_stage ADD COLUMN IF NOT EXISTS periods_available int;
ALTER TABLE dm_obligation_stage ADD COLUMN IF NOT EXISTS source_rows int;
ALTER TABLE dm_obligation_stage ADD COLUMN IF NOT EXISTS grain_rows int;
ALTER TABLE dm_obligation_stage ADD COLUMN IF NOT EXISTS replicated_rows int;

-- ===========================================================================
-- The seven "-1" display tables, as the FY2027 request page reads them.
--
-- Separate from dm_exhibit_line on purpose. That table is the PROGRAM spine: it
-- reads p1/p1r/r1 across eight books so a weapon-system budget line can be
-- followed through its restatements, and /program, the weapons-book crosswalk
-- and EXH-01..EXH-09 all depend on its grain. These tables are the DISPLAY
-- spine: all seven exhibits, the latest two books, carrying the hierarchy the
-- exhibit is printed in -- appropriation, budget activity, budget sub-activity
-- or activity group, budget line item or sub-activity group -- so the request
-- can be drilled into rather than listed flat.
--
-- The memo rules are per exhibit and each one is the source's own evidence, not
-- a convention; the ETL header sets out all seven with what was measured for
-- each. The one that reads like the others and is not: M-1's Include-in-TOA = N
-- rows are five negative "Less Reimbursables" offsets that the published M-1
-- total INCLUDES, so they are flagged is_offset and counted, while R-1's and
-- O-1's Include-in-TOA = N rows really are outside total obligation authority
-- and are flagged is_memo and excluded.
CREATE TABLE IF NOT EXISTS dm_pb_line (
  id                    bigserial PRIMARY KEY,
  load_id               bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  pb_year               int  NOT NULL,   -- which book
  exhibit               text NOT NULL,   -- c1 | m1 | o1 | p1 | p1r | r1 | rf1
  sheet_name            text NOT NULL,   -- C-1 publishes one sheet per year
  account               text NOT NULL,   -- exhibit symbol, e.g. 2020A, 493001A
  account_main          text,            -- 2020
  account_sub           text,            -- 01, where the symbol carries one
  treasury_agency       text,            -- 021
  treasury_account      text,            -- 021-2020
  account_title         text,
  component             text,            -- from the symbol, not the drifting Organization column
  organization          text,            -- as published
  budget_activity       text,
  budget_activity_title text,
  bsa                   text,            -- BSA, or AG/BSA on O-1 and RF-1
  bsa_title             text,
  line_number           text,
  bli                   text,            -- BLI, SAG/BLI, PE/BLI, or the construction project
  bli_title             text,
  cost_type             text,
  cost_type_title       text,
  location              text,            -- C-1 only: installation, state or country
  is_memo               boolean NOT NULL DEFAULT false,
  is_offset             boolean NOT NULL DEFAULT false,
  memo_reason           text,
  include_in_toa        text,
  fiscal_year           int  NOT NULL,
  fy_role               text NOT NULL,   -- prior_actual | enacted | request | other
  amount_k              numeric(20,3) NOT NULL DEFAULT 0,
  discretionary_k       numeric(20,3) NOT NULL DEFAULT 0,
  mandatory_k           numeric(20,3) NOT NULL DEFAULT 0,
  quantity              numeric(16,3) NOT NULL DEFAULT 0,
  total_column          text,
  total_basis           text NOT NULL,
  component_count       int  NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS dm_pb_line_year_idx
  ON dm_pb_line (load_id, pb_year, fiscal_year, is_memo);
CREATE INDEX IF NOT EXISTS dm_pb_line_tree_idx
  ON dm_pb_line (load_id, pb_year, exhibit, account, budget_activity, bsa, bli);

-- Every "-1" sheet states its own column totals on a "Total of Displayed Rows"
-- line above the header. This table puts that published figure beside what the
-- extract counted and what it set aside as memo, per sheet and fiscal year.
-- PB-01 asserts the two agree to the dollar, which is what makes the memo rules
-- checkable rather than merely argued: a rule that drops a row it should not
-- stops matching the Department's own footer immediately.
CREATE TABLE IF NOT EXISTS dm_pb_tieout (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  pb_year       int  NOT NULL,
  exhibit       text NOT NULL,
  sheet_name    text NOT NULL,
  fiscal_year   int  NOT NULL,
  published_k   numeric(20,3),           -- null where the sheet states no total
  counted_k     numeric(20,3) NOT NULL DEFAULT 0,
  memo_k        numeric(20,3) NOT NULL DEFAULT 0,
  difference_k  numeric(20,3),
  row_count     int NOT NULL DEFAULT 0,
  UNIQUE (load_id, pb_year, exhibit, sheet_name, fiscal_year)
);

-- Files A and B at the end of each month held. Cumulative: a row is the year to
-- date, and two months of one year are never added. obligations is File A's figure,
-- direct plus reimbursable. The File B columns are null where only File A is held.
CREATE TABLE IF NOT EXISTS dm_account_month (
  id                       bigserial PRIMARY KEY,
  load_id                  bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year              int  NOT NULL,
  fiscal_month             int  NOT NULL,      -- 1 = October
  month_end                date NOT NULL,
  submission_period        text NOT NULL,
  agency_code              text NOT NULL,      -- 'DOW' is the Department
  appropriation            text NOT NULL,      -- 'ALL' on the Department row
  resources                numeric(20,2) NOT NULL,
  obligations              numeric(20,2) NOT NULL,
  outlays                  numeric(20,2) NOT NULL,
  unobligated              numeric(20,2) NOT NULL,
  obligations_b            numeric(20,2),
  obligations_direct       numeric(20,2),
  obligations_reimbursable numeric(20,2),
  UNIQUE (load_id, fiscal_year, fiscal_month, agency_code, appropriation)
);

-- The SF 133 against File A: every account, every month that both hold. Two reports
-- of the same ledgers, so a gap is an error or a correction in one of them. finding
-- names the Treasury account it stands in; it is null where the two agree.
CREATE TABLE IF NOT EXISTS dm_sf133_tie (
  id                 bigserial PRIMARY KEY,
  load_id            bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year        int  NOT NULL,
  fiscal_month       int  NOT NULL,          -- 1 = October
  agency_code        text NOT NULL,
  account_code       text NOT NULL,
  account_title      text,
  resources_a        numeric(20,2) NOT NULL,
  resources_sf133    numeric(20,2) NOT NULL,
  obligations_a      numeric(20,2) NOT NULL,
  obligations_sf133  numeric(20,2) NOT NULL,
  agrees             boolean NOT NULL,       -- within 1% or $100M, whichever is larger
  sf133_published    date,
  finding            text,
  UNIQUE (load_id, fiscal_year, fiscal_month, agency_code, account_code)
);

-- The files on the Comptroller's budget page, from the knowledge base's download
-- list. The knowledge base holds the files; the page links to the originals.
CREATE TABLE IF NOT EXISTS dm_pb_document (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  pb_year       int  NOT NULL,
  doc_id        text NOT NULL,           -- the knowledge base's own number
  kind          text NOT NULL,           -- exh | sum | om | other
  title         text NOT NULL,
  format        text NOT NULL,
  byte_size     bigint NOT NULL,
  sha256        text NOT NULL,
  source_url    text NOT NULL,
  downloaded_on date NOT NULL,
  UNIQUE (load_id, doc_id)
);

-- ===========================================================================
-- Execution detail: File B at the grain it is reported at.
--
-- The rollup tables above answer "how much was obligated"; these answer "on
-- what, out of which account, under what kind of money, and how far through the
-- pipeline". The join key on every row is the Treasury account symbol, which is
-- what ties this back to the Statement of Budgetary Resources and forward to
-- the exhibit spine's treasury_account.
--
-- fund_life is derived, not published: it is read off the period of
-- availability, because annual money expires on 30 September and multi-year and
-- no-year money does not, and a year-end obligation rate that mixes the two
-- answers no question at all. That single distinction is why this table exists
-- in September.
CREATE TABLE IF NOT EXISTS dm_exec_detail (
  id                   bigserial PRIMARY KEY,
  load_id              bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year          int  NOT NULL,
  scope                text NOT NULL,
  treasury_account     text NOT NULL,
  object_class_code    text NOT NULL,
  activity_id          text,
  activity_kind        text,            -- code | park | collapsed | none
  activity_count       int  NOT NULL DEFAULT 1,
  funding_source       text,            -- D direct, R reimbursable
  defc                 text,            -- disaster and emergency fund code
  fund_life            text,            -- annual | multi-year (n) | no-year | unknown
  source_rows          int  NOT NULL DEFAULT 1,
  is_replicated        boolean NOT NULL DEFAULT false,
  obligations          numeric(20,2) NOT NULL DEFAULT 0,
  undelivered_unpaid   numeric(20,2) NOT NULL DEFAULT 0,
  undelivered_unpaid_bf numeric(20,2) NOT NULL DEFAULT 0,
  delivered_unpaid     numeric(20,2) NOT NULL DEFAULT 0,
  gross_outlays        numeric(20,2) NOT NULL DEFAULT 0,
  outlays_prepaid      numeric(20,2) NOT NULL DEFAULT 0,
  outlays_paid         numeric(20,2) NOT NULL DEFAULT 0,
  deobligations        numeric(20,2) NOT NULL DEFAULT 0,
  upward_adjustments   numeric(20,2) NOT NULL DEFAULT 0,
  downward_adjustments numeric(20,2) NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS dm_exec_detail_fy_idx
  ON dm_exec_detail (load_id, fiscal_year, treasury_account);
CREATE INDEX IF NOT EXISTS dm_exec_detail_oc_idx
  ON dm_exec_detail (load_id, fiscal_year, object_class_code);

CREATE TABLE IF NOT EXISTS dm_exec_account (
  id                   bigserial PRIMARY KEY,
  load_id              bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year          int  NOT NULL,
  treasury_account     text NOT NULL,
  treasury_account_name text,
  federal_account      text,
  federal_account_name text,
  agency_code          text,
  agency_name          text,
  budget_function      text,
  budget_subfunction   text,
  fund_life            text,
  UNIQUE (load_id, fiscal_year, treasury_account)
);

-- From the FY2026 submission the program activity NAME is null on every row --
-- the key identifies the activity but nothing reads it. The dimension is kept
-- so the page can say that rather than borrow a name from another year's row
-- that happens to share a key.
CREATE TABLE IF NOT EXISTS dm_exec_activity (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year   int  NOT NULL,
  activity_id   text NOT NULL,
  activity_kind text,
  activity_name text,
  UNIQUE (load_id, fiscal_year, activity_id)
);

CREATE TABLE IF NOT EXISTS dm_exec_account_fy (
  id                   bigserial PRIMARY KEY,
  load_id              bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year          int  NOT NULL,
  scope                text NOT NULL,
  treasury_account     text NOT NULL,
  fund_life            text,
  detail_rows          int  NOT NULL DEFAULT 0,
  obligations          numeric(20,2) NOT NULL DEFAULT 0,
  undelivered_unpaid   numeric(20,2) NOT NULL DEFAULT 0,
  undelivered_unpaid_bf numeric(20,2) NOT NULL DEFAULT 0,
  delivered_unpaid     numeric(20,2) NOT NULL DEFAULT 0,
  gross_outlays        numeric(20,2) NOT NULL DEFAULT 0,
  outlays_prepaid      numeric(20,2) NOT NULL DEFAULT 0,
  outlays_paid         numeric(20,2) NOT NULL DEFAULT 0,
  deobligations        numeric(20,2) NOT NULL DEFAULT 0,
  upward_adjustments   numeric(20,2) NOT NULL DEFAULT 0,
  downward_adjustments numeric(20,2) NOT NULL DEFAULT 0,
  UNIQUE (load_id, fiscal_year, scope, treasury_account)
);

CREATE TABLE IF NOT EXISTS dm_exec_object_class_fy (
  id                   bigserial PRIMARY KEY,
  load_id              bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year          int  NOT NULL,
  scope                text NOT NULL,
  object_class_code    text NOT NULL,
  object_class_name    text,
  major_class          text,
  detail_rows          int  NOT NULL DEFAULT 0,
  obligations          numeric(20,2) NOT NULL DEFAULT 0,
  undelivered_unpaid   numeric(20,2) NOT NULL DEFAULT 0,
  undelivered_unpaid_bf numeric(20,2) NOT NULL DEFAULT 0,
  delivered_unpaid     numeric(20,2) NOT NULL DEFAULT 0,
  gross_outlays        numeric(20,2) NOT NULL DEFAULT 0,
  outlays_prepaid      numeric(20,2) NOT NULL DEFAULT 0,
  outlays_paid         numeric(20,2) NOT NULL DEFAULT 0,
  deobligations        numeric(20,2) NOT NULL DEFAULT 0,
  upward_adjustments   numeric(20,2) NOT NULL DEFAULT 0,
  downward_adjustments numeric(20,2) NOT NULL DEFAULT 0,
  UNIQUE (load_id, fiscal_year, scope, object_class_code)
);

-- File A at account grain: the resources a program year's obligations are
-- measured against. dm_sbr_dim keeps only the forty largest accounts, which is
-- right for a ranking and wrong for a denominator -- an account left out would
-- show File B obligations against nothing. Every Department account is kept.
--
-- bpoa / epoa are the period of availability as published. bpoa is the PROGRAM
-- YEAR: FY2025 procurement money is still being obligated in FY2026, and its
-- FY2026 figures sit in the FY2026 submission beside FY2026 money. Null on
-- no-year accounts, which have no program year. POA-01 re-derives both from the
-- Treasury account symbol, which writes them independently.
CREATE TABLE IF NOT EXISTS dm_exec_resource (
  id                        bigserial PRIMARY KEY,
  load_id                   bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year               int  NOT NULL,
  scope                     text NOT NULL,
  treasury_account          text NOT NULL,
  treasury_account_name     text,
  federal_account           text,
  federal_account_name      text,
  agency_code               text,
  bpoa                      int,
  epoa                      int,
  availability_type         text,
  fund_life                 text,
  submission_period         text,
  source_rows               int NOT NULL DEFAULT 1,
  ba_appropriated           numeric(20,2) NOT NULL DEFAULT 0,
  unobligated_bf            numeric(20,2) NOT NULL DEFAULT 0,
  adjustments_to_unob_bf    numeric(20,2) NOT NULL DEFAULT 0,
  borrowing_authority       numeric(20,2) NOT NULL DEFAULT 0,
  contract_authority        numeric(20,2) NOT NULL DEFAULT 0,
  spending_auth_offsetting  numeric(20,2) NOT NULL DEFAULT 0,
  other_budgetary_resources numeric(20,2) NOT NULL DEFAULT 0,
  total_budgetary_resources numeric(20,2) NOT NULL DEFAULT 0,
  obligations_incurred      numeric(20,2) NOT NULL DEFAULT 0,
  deobligations             numeric(20,2) NOT NULL DEFAULT 0,
  unobligated_balance       numeric(20,2) NOT NULL DEFAULT 0,
  gross_outlays             numeric(20,2) NOT NULL DEFAULT 0,
  UNIQUE (load_id, fiscal_year, scope, treasury_account)
);
CREATE INDEX IF NOT EXISTS dm_exec_resource_poa_idx
  ON dm_exec_resource (load_id, fiscal_year, bpoa);

CREATE TABLE IF NOT EXISTS dm_exec_fy (
  id                 bigserial PRIMARY KEY,
  load_id            bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year        int  NOT NULL,
  scope              text NOT NULL,
  submission_period  text,
  source_rows        int  NOT NULL DEFAULT 0,
  detail_rows        int  NOT NULL DEFAULT 0,
  collapsed_rows     int  NOT NULL DEFAULT 0,
  has_detail         boolean NOT NULL DEFAULT false,
  accounts           int  NOT NULL DEFAULT 0,
  object_classes     int  NOT NULL DEFAULT 0,
  activities         int  NOT NULL DEFAULT 0,
  has_activity_names boolean NOT NULL DEFAULT false,
  obligations        numeric(20,2) NOT NULL DEFAULT 0,
  UNIQUE (load_id, fiscal_year, scope)
);

-- ===========================================================================
-- Execution timing, from the contract files.
--
-- File B holds one submission per fiscal year, so it carries no within-year
-- series at all and cannot answer when money moved. Contract actions carry a
-- date, so timing is answered from FPDS and labelled as what it is: contract
-- obligations: a THIRD of Department obligations (33.9% in FY2025), not the
-- whole. There is no Department-wide within-year series in these sources at
-- all -- File A and File B publish one submission per fiscal year -- so this is
-- the only timing signal available, and the page states its coverage.
CREATE TABLE IF NOT EXISTS dm_fpds_day (
  id             bigserial PRIMARY KEY,
  load_id        bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year    int NOT NULL,
  day_of_fy      int NOT NULL,          -- 1 = 1 October
  obligation     numeric(20,2) NOT NULL DEFAULT 0,
  action_count   int NOT NULL DEFAULT 0,
  cum_obligation numeric(20,2) NOT NULL DEFAULT 0,
  cum_actions    int NOT NULL DEFAULT 0,
  UNIQUE (load_id, fiscal_year, day_of_fy)
);

CREATE TABLE IF NOT EXISTS dm_fpds_month (
  id           bigserial PRIMARY KEY,
  load_id      bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year  int NOT NULL,
  fy_month     int NOT NULL,            -- 1 = October, 12 = September
  month_label  text NOT NULL,
  dimension    text NOT NULL,
  dim_key      text NOT NULL,
  dim_label    text NOT NULL,
  obligation   numeric(20,2) NOT NULL DEFAULT 0,
  action_count int NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS dm_fpds_month_idx
  ON dm_fpds_month (load_id, dimension, dim_key, fiscal_year, fy_month);

CREATE TABLE IF NOT EXISTS dm_fpds_eoy (
  id                bigserial PRIMARY KEY,
  load_id           bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year       int NOT NULL,
  dimension         text NOT NULL,
  dim_key           text NOT NULL,
  dim_label         text NOT NULL,
  fy_obligation     numeric(20,2) NOT NULL DEFAULT 0,
  fy_actions        int NOT NULL DEFAULT 0,
  sep_obligation    numeric(20,2) NOT NULL DEFAULT 0,
  sep_share_pct     numeric(12,4) NOT NULL DEFAULT 0,
  q4_obligation     numeric(20,2) NOT NULL DEFAULT 0,
  q4_share_pct      numeric(12,4) NOT NULL DEFAULT 0,
  last5_obligation  numeric(20,2) NOT NULL DEFAULT 0,
  last5_share_pct   numeric(12,4) NOT NULL DEFAULT 0,
  months_observed   int NOT NULL DEFAULT 0,
  is_complete_year  boolean NOT NULL DEFAULT false
);
CREATE INDEX IF NOT EXISTS dm_fpds_eoy_idx
  ON dm_fpds_eoy (load_id, dimension, fiscal_year, sep_obligation DESC);

CREATE TABLE IF NOT EXISTS dm_fpds_year (
  id                   bigserial PRIMARY KEY,
  load_id              bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year          int NOT NULL,
  last_day_of_fy       int NOT NULL,
  last_action_date     date,
  obligation           numeric(20,2) NOT NULL DEFAULT 0,
  action_count         int NOT NULL DEFAULT 0,
  is_complete_year     boolean NOT NULL DEFAULT false,
  full_months_observed int NOT NULL DEFAULT 0,
  UNIQUE (load_id, fiscal_year)
);

-- A signal is a question, not a finding. Every row carries the evidence it was
-- computed from and the method that produced it, because a deviation from a
-- category's own history has many innocent explanations -- a multiyear
-- definitisation, an exercised option, a supplemental -- and the page has no
-- way to tell them apart. Nothing here observes impropriety and the page must
-- not write as if it does.
CREATE TABLE IF NOT EXISTS dm_exec_signal (
  id             bigserial PRIMARY KEY,
  load_id        bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  signal_kind    text NOT NULL,   -- eoy_deviation | spike | pace | new_activity | eoy_projection | eoy_concentration
  dimension      text NOT NULL,
  dim_key        text NOT NULL,
  dim_label      text NOT NULL,
  fiscal_year    int,
  metric         numeric(20,4),
  baseline       numeric(20,4),
  mad            numeric(20,4),
  deviation      numeric(12,4),   -- robust z, capped at +/-99; null where not computable
  amount         numeric(20,2),
  baseline_years int NOT NULL DEFAULT 0,
  full_baseline  boolean NOT NULL DEFAULT true,
  direction      text,
  headline       text NOT NULL,
  evidence       text NOT NULL,
  method         text NOT NULL,
  severity_rank  int NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS dm_exec_signal_idx
  ON dm_exec_signal (load_id, signal_kind, severity_rank);

CREATE TABLE IF NOT EXISTS dm_exec_executor (
  id                     bigserial PRIMARY KEY,
  load_id                bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year            int NOT NULL,
  dim_key                text NOT NULL,
  dim_label              text NOT NULL,
  ytd_obligation         numeric(20,2) NOT NULL DEFAULT 0,
  ytd_norm               numeric(20,2) NOT NULL DEFAULT 0,
  pace_pct               numeric(12,4),
  months_observed        int NOT NULL DEFAULT 0,
  sep_share_median_pct   numeric(12,4),
  last5_share_median_pct numeric(12,4),
  projected_sep          numeric(20,2),
  projected_sep_low      numeric(20,2),
  projected_sep_high     numeric(20,2),
  baseline_years         int NOT NULL DEFAULT 0,
  actions_ytd            int NOT NULL DEFAULT 0,
  rank_in_fy             int NOT NULL DEFAULT 0,
  UNIQUE (load_id, fiscal_year, dim_key)
);

CREATE TABLE IF NOT EXISTS dm_fpds_action (
  id                bigserial PRIMARY KEY,
  load_id           bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year       int NOT NULL,
  bucket            text NOT NULL,   -- largest | september | last5 | september_supplies
  rank_in_bucket    int NOT NULL,
  action_date       date,
  day_of_fy         int,
  days_to_year_end  int,
  award_id_piid     text,
  recipient_name    text,
  recipient_state   text,
  sub_agency        text,
  office            text,
  psc               text,
  psc_description   text,
  psc_class         text,
  psc_class_label   text,
  psc_kind          text,
  naics_description text,
  pricing           text,
  competition       text,
  action_type       text,
  obligation        numeric(20,2) NOT NULL DEFAULT 0,
  description       text
);
CREATE INDEX IF NOT EXISTS dm_fpds_action_idx
  ON dm_fpds_action (load_id, fiscal_year, bucket, rank_in_bucket);

-- The reporting frontier: where the contract file substantially IS, which is not
-- where its maximum action date is.
--
-- The FY2026 extract runs to 2026-08-04 and is complete only to the end of
-- April. October through April carry 280,000 to 400,000 actions a month; May
-- carries 75,000 and June, July and August carry 180 between them. Reading the
-- maximum date as the extent of the file drew the cumulative curve flat for
-- three months, reported ten whole months observed where there were seven, and
-- compared seven real months of the live year against ten of every prior year --
-- which put every sub-agency's pace at 68-99% of its own norm when the true
-- figures are 104-127%. That is a wrong answer on a decision page, not a
-- cosmetic one, so the frontier is now derived and published.
ALTER TABLE dm_fpds_year ADD COLUMN IF NOT EXISTS frontier_day_of_fy int;
ALTER TABLE dm_fpds_year ADD COLUMN IF NOT EXISTS frontier_date date;
ALTER TABLE dm_fpds_year ADD COLUMN IF NOT EXISTS frontier_obligation numeric(20,2);
ALTER TABLE dm_fpds_year ADD COLUMN IF NOT EXISTS frontier_actions int;
ALTER TABLE dm_fpds_year ADD COLUMN IF NOT EXISTS tail_actions int;
ALTER TABLE dm_fpds_year ADD COLUMN IF NOT EXISTS tail_obligation numeric(20,2);

-- The public submission calendar, so the site can say how far behind it is.
--
-- The account files carry the period they were extracted at; a period number
-- means nothing without the calendar of what has actually been published.
-- Measured on 2026-09-10: the warehouse held FY2026 P09 (June, revealed
-- 2026-07-31) while FY2026 P10 (July) had been revealed on 2026-09-01 and was
-- not in it, because the warehouse snapshot was taken on 21 August. The site
-- had no way to say so, and therefore presented June as current.
--
-- Fetched from USASpending rather than derived, so it carries its own vintage:
-- a calendar is only evidence of what was published as at the date it was read.
CREATE TABLE IF NOT EXISTS dm_submission_period (
  id                  bigserial PRIMARY KEY,
  load_id             bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year         int,
  fiscal_month        int,          -- 1 = October, 12 = September
  fiscal_quarter      int,
  is_quarter          boolean NOT NULL DEFAULT false,
  period_start        date,
  period_end          date,
  submission_due_date date,
  reveal_date         date,
  is_revealed         boolean NOT NULL DEFAULT false
);
-- 2026-12-30: a month the collector asked for and DoD filed nothing separate for.
ALTER TABLE dm_submission_period ADD COLUMN IF NOT EXISTS not_filed boolean DEFAULT false;
CREATE INDEX IF NOT EXISTS dm_submission_period_idx
  ON dm_submission_period (load_id, fiscal_year, fiscal_month, is_quarter);

-- 2026-09-10 -- the PROGRAM YEAR on every File B account. A fiscal year's File B
-- carries every program year still executing in it -- FY2026 obligations include
-- $186.8B of FY2025 money and $22.8B of FY2024 -- and an execution rate that
-- mixes them answers no question a program office asks. bpoa is published; it
-- was read for fund_life and then thrown away. Null on no-year accounts.
ALTER TABLE dm_exec_account ADD COLUMN IF NOT EXISTS bpoa int;
ALTER TABLE dm_exec_account ADD COLUMN IF NOT EXISTS epoa int;
ALTER TABLE dm_exec_account ADD COLUMN IF NOT EXISTS availability_type text;
CREATE INDEX IF NOT EXISTS dm_exec_account_poa_idx
  ON dm_exec_account (load_id, fiscal_year, bpoa);

-- 2026-09-11 -- DIRECT OR REIMBURSABLE on every File B rollup. File B marks each
-- row D or R, and the rollups used to add the two. A reimbursable obligation is
-- work performed for a customer and paid back; when that customer is another
-- Department account the same work is also its direct obligation, so a total
-- that adds both counts it twice. FY2025: $212.9B of $1,451.1B File B
-- obligations (14.7%) were reimbursable, $152.0B of it in the Defense Working
-- Capital Fund. Nullable on purpose: NULL means "not loaded with the split", and
-- every reader withholds rather than reading a zero as "no direct execution".
ALTER TABLE dm_exec_account_fy ADD COLUMN IF NOT EXISTS obligations_direct numeric(20,2);
ALTER TABLE dm_exec_account_fy ADD COLUMN IF NOT EXISTS obligations_reimbursable numeric(20,2);
ALTER TABLE dm_exec_account_fy ADD COLUMN IF NOT EXISTS gross_outlays_direct numeric(20,2);
ALTER TABLE dm_exec_account_fy ADD COLUMN IF NOT EXISTS gross_outlays_reimbursable numeric(20,2);
ALTER TABLE dm_exec_account_fy ADD COLUMN IF NOT EXISTS undelivered_unpaid_direct numeric(20,2);
ALTER TABLE dm_exec_account_fy ADD COLUMN IF NOT EXISTS undelivered_unpaid_reimbursable numeric(20,2);
ALTER TABLE dm_exec_account_fy ADD COLUMN IF NOT EXISTS delivered_unpaid_direct numeric(20,2);
ALTER TABLE dm_exec_account_fy ADD COLUMN IF NOT EXISTS delivered_unpaid_reimbursable numeric(20,2);
ALTER TABLE dm_exec_account_fy ADD COLUMN IF NOT EXISTS deobligations_direct numeric(20,2);
ALTER TABLE dm_exec_account_fy ADD COLUMN IF NOT EXISTS deobligations_reimbursable numeric(20,2);
ALTER TABLE dm_exec_object_class_fy ADD COLUMN IF NOT EXISTS obligations_direct numeric(20,2);
ALTER TABLE dm_exec_object_class_fy ADD COLUMN IF NOT EXISTS obligations_reimbursable numeric(20,2);
ALTER TABLE dm_exec_object_class_fy ADD COLUMN IF NOT EXISTS gross_outlays_direct numeric(20,2);
ALTER TABLE dm_exec_object_class_fy ADD COLUMN IF NOT EXISTS gross_outlays_reimbursable numeric(20,2);
ALTER TABLE dm_exec_object_class_fy ADD COLUMN IF NOT EXISTS undelivered_unpaid_direct numeric(20,2);
ALTER TABLE dm_exec_object_class_fy ADD COLUMN IF NOT EXISTS undelivered_unpaid_reimbursable numeric(20,2);
ALTER TABLE dm_exec_object_class_fy ADD COLUMN IF NOT EXISTS delivered_unpaid_direct numeric(20,2);
ALTER TABLE dm_exec_object_class_fy ADD COLUMN IF NOT EXISTS delivered_unpaid_reimbursable numeric(20,2);
ALTER TABLE dm_exec_object_class_fy ADD COLUMN IF NOT EXISTS deobligations_direct numeric(20,2);
ALTER TABLE dm_exec_object_class_fy ADD COLUMN IF NOT EXISTS deobligations_reimbursable numeric(20,2);
ALTER TABLE dm_exec_fy ADD COLUMN IF NOT EXISTS obligations_direct numeric(20,2);
ALTER TABLE dm_exec_fy ADD COLUMN IF NOT EXISTS obligations_reimbursable numeric(20,2);
ALTER TABLE dm_obligation_stage ADD COLUMN IF NOT EXISTS obligations_incurred_direct numeric(20,2);
ALTER TABLE dm_obligation_stage ADD COLUMN IF NOT EXISTS obligations_incurred_reimbursable numeric(20,2);
ALTER TABLE dm_obligation_stage ADD COLUMN IF NOT EXISTS undelivered_orders_unpaid_direct numeric(20,2);
ALTER TABLE dm_obligation_stage ADD COLUMN IF NOT EXISTS undelivered_orders_unpaid_reimbursable numeric(20,2);
ALTER TABLE dm_obligation_stage ADD COLUMN IF NOT EXISTS delivered_orders_unpaid_direct numeric(20,2);
ALTER TABLE dm_obligation_stage ADD COLUMN IF NOT EXISTS delivered_orders_unpaid_reimbursable numeric(20,2);
ALTER TABLE dm_obligation_stage ADD COLUMN IF NOT EXISTS gross_outlays_direct numeric(20,2);
ALTER TABLE dm_obligation_stage ADD COLUMN IF NOT EXISTS gross_outlays_reimbursable numeric(20,2);
ALTER TABLE dm_obligation_stage ADD COLUMN IF NOT EXISTS deobligations_direct numeric(20,2);
ALTER TABLE dm_obligation_stage ADD COLUMN IF NOT EXISTS deobligations_reimbursable numeric(20,2);

-- ===========================================================================
-- Raw data, as the files hold it.
--
-- Every file the extract reads, shown before anything is done to it: the first
-- five records of each source with every column it carries, in the file's own
-- column order and under the file's own names. Nothing here is a measure. A
-- value is stored as the text the file holds -- a spreadsheet number stays the
-- number, a null stays null, an empty cell stays an empty string -- so a reader
-- can check a figure on another page against the record it started from, and
-- can see what the files do NOT carry (File A has no direct/reimbursable flag;
-- File B does).
CREATE TABLE IF NOT EXISTS dm_raw_source (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  source_key    text NOT NULL,
  group_label   text NOT NULL,
  label         text NOT NULL,
  file_format   text NOT NULL,          -- parquet | xlsx | json
  file_path     text NOT NULL,          -- relative to the data root, or the API URL
  sample_path   text NOT NULL,          -- the partition, workbook or endpoint the rows come from
  sheet_name    text,
  total_rows    bigint,                 -- every row in file_path, not just the sample
  file_count    int,
  column_count  int NOT NULL,
  columns_json  text NOT NULL,          -- [{name, type}] in file order
  preamble_json text,                   -- rows printed above a workbook's header
  note          text,
  sort_order    int NOT NULL DEFAULT 0,
  UNIQUE (load_id, source_key)
);

CREATE TABLE IF NOT EXISTS dm_raw_row (
  id           bigserial PRIMARY KEY,
  load_id      bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  source_key   text NOT NULL,
  row_no       int NOT NULL,
  values_json  text NOT NULL,           -- one value per column of the source, as text or null
  UNIQUE (load_id, source_key, row_no)
);

-- ----------------------------------- NFRs and the audit-risk object (/nfr) ---
-- The Notice of Findings and Recommendations is the unit an auditor actually
-- issues, and it is NOT a public document. What the DoD OIG publishes each year
-- is the COUNT of notices and a roster of material weaknesses. So the finest
-- grain available here is the material weakness, and the ten-element audit-risk
-- object is built at that grain rather than pretending to a notice population
-- nobody outside the audit holds.

-- One row per audited fiscal year. entity_rows_published is false for a year
-- whose per-entity table does not foot to its own published total; the rows are
-- then withheld rather than published with a caveat, because a table that does
-- not foot is a transcription, not a figure.
CREATE TABLE IF NOT EXISTS dm_nfr_year (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year   int NOT NULL,
  opinion       text NOT NULL,
  nfrs_issued   int,
  nfrs_new      int,
  nfrs_reissued int,
  nfrs_closed   int,
  mw_total      int,                    -- all reporting entities, not Agency-Wide
  noncompliance_total int,
  mw_agency_wide int,
  entity_rows_published boolean NOT NULL DEFAULT false,
  roster_published      boolean NOT NULL DEFAULT false,
  citation      text NOT NULL,
  source_url    text,
  note          text,
  UNIQUE (load_id, fiscal_year)
);

CREATE TABLE IF NOT EXISTS dm_nfr_entity (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year   int NOT NULL,
  sort_order    int NOT NULL,
  entity        text NOT NULL,
  mw_count      int,
  noncompliance_count int,
  nfr_count     int NOT NULL,
  citation      text NOT NULL,
  UNIQUE (load_id, fiscal_year, entity)
);
CREATE INDEX IF NOT EXISTS dm_nfr_entity_idx ON dm_nfr_entity (load_id, fiscal_year, sort_order);

-- The roster as each report prints it. mw_key is this site's canonical pairing
-- across years and is a judgement; printed_label is always kept beside it.
CREATE TABLE IF NOT EXISTS dm_nfr_mw (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year   int NOT NULL,
  rank_in_report int NOT NULL,
  mw_key        text NOT NULL,
  printed_label text NOT NULL,
  obstacle      text NOT NULL,
  citation      text NOT NULL,
  UNIQUE (load_id, fiscal_year, mw_key)
);
CREATE INDEX IF NOT EXISTS dm_nfr_mw_key_idx ON dm_nfr_mw (load_id, mw_key, fiscal_year);

CREATE TABLE IF NOT EXISTS dm_nfr_object (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  mw_key        text NOT NULL,
  label         text NOT NULL,
  obstacle      text NOT NULL,
  first_roster_year int NOT NULL,
  last_roster_year  int NOT NULL,
  roster_years_present   int NOT NULL,
  roster_years_available int NOT NULL,
  outcome_state text NOT NULL,
  expected_relationship text NOT NULL,
  data_required text NOT NULL,
  coverage      text NOT NULL CHECK (coverage IN ('testable','partial','absent')),
  coverage_note text NOT NULL,
  sort_order    int NOT NULL DEFAULT 100,
  UNIQUE (load_id, mw_key)
);

-- The ten elements, long-form, so each carries its own basis and citation.
-- basis is the same discipline as match_method on the crosswalks: `reported`
-- means the cited document states it, `derived` means this site read it out of
-- the document's narrative. Element 10 is always derived, and is computed from
-- dm_nfr_mw rather than written by the extract.
CREATE TABLE IF NOT EXISTS dm_nfr_element (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  mw_key        text NOT NULL,
  element_no    int NOT NULL CHECK (element_no BETWEEN 1 AND 10),
  element_name  text NOT NULL,
  element_text  text NOT NULL,
  basis         text NOT NULL CHECK (basis IN ('reported','derived')),
  citation      text NOT NULL,
  UNIQUE (load_id, mw_key, element_no)
);
CREATE INDEX IF NOT EXISTS dm_nfr_element_idx ON dm_nfr_element (load_id, mw_key, element_no);

-- =========================================================================
-- SBR assurance: the Budgetary Resources material weakness, worked end to end
--
-- /nfr scores this weakness `testable` because File A IS the Statement of
-- Budgetary Resources. These tables are what that score is worth: a test
-- catalogue with criteria, an exception population, a risk-scored case queue,
-- a remediation workflow, and the run history that shows whether a remediation
-- held. The tests run INSIDE the load transaction, so every `npm run refresh`
-- is a monitoring cycle rather than a one-off analysis.
--
-- Three rules govern this whole subsystem.
--
-- 1. A TEST IS NOT PUBLISHED UNLESS ITS EXCEPTIONS MEAN SOMETHING. Two obvious
--    tests were written, run against the real population, and DROPPED because
--    what they flag is a property of the published file rather than a control
--    failure: per-account component footing (File A does not publish the
--    deduction lines, so components exceed the total on 231 of 943 FY2025
--    accounts by $226.1B) and gross outlays against total resources (outlays
--    include payment against prior-year obligations, so a third of accounts
--    "fail" by design). Both are recorded as `not_testable` with the reason.
--    A queue of 300 false exceptions destroys a remediation programme faster
--    than no queue at all.
--
-- 2. NOTHING HERE CONCLUDES THAT A MISSTATEMENT EXISTS. Every test identifies
--    where a question has to be asked, names the criterion that makes it a
--    question, and stops. The auditor's conclusion is not this site's to make,
--    and the local model is instructed in the same terms.
--
-- 3. DERIVED AND USER-OWNED ARE SEPARATE TABLES. The load replaces everything
--    derived. A case's workflow state, owner, root cause and evidence are
--    entered by a person and must survive every subsequent load, so they live
--    in their own tables that the load never deletes from.
-- =========================================================================

-- The use case charter (WP0). One row per element, so the page renders the
-- charter from data and the copilot grounds on the same rows a reader sees.
CREATE TABLE IF NOT EXISTS dm_sbr_charter (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  sort_order    int NOT NULL,
  element       text NOT NULL,
  value         text NOT NULL,
  basis         text NOT NULL CHECK (basis IN ('reported','derived')),
  citation      text NOT NULL,
  UNIQUE (load_id, element)
);

-- The test catalogue. `kind` is the honest axis:
--   exception    -- runs, produces an exception population
--   assurance    -- runs, and passing IS the evidence (0 exceptions expected)
--   not_testable -- cannot be tested from these sources; the reason is the row
CREATE TABLE IF NOT EXISTS dm_sbr_test (
  code          text PRIMARY KEY,
  name          text NOT NULL,
  kind          text NOT NULL CHECK (kind IN ('exception','assurance','not_testable')),
  assertion     text NOT NULL,        -- completeness | existence | rights | valuation | presentation
  risk          text NOT NULL,        -- what could be materially wrong
  criterion     text NOT NULL,        -- the authority that makes it a question
  method        text NOT NULL,        -- what the SQL actually does, in words
  severity      text NOT NULL CHECK (severity IN ('critical','high','moderate','informational')),
  exposure_basis text NOT NULL,       -- what the dollar figure on an exception means
  limitation    text,                 -- required when kind = 'not_testable'
  sort_order    int NOT NULL DEFAULT 100
);

-- One row per (load, test, fiscal year). This is the control-performance
-- history: it is what makes "did the remediation hold" answerable, and it is
-- never deleted for prior loads -- the trend IS the evidence.
CREATE TABLE IF NOT EXISTS dm_sbr_run (
  id              bigserial PRIMARY KEY,
  load_id         bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  test_code       text NOT NULL REFERENCES dm_sbr_test(code) ON DELETE CASCADE,
  fiscal_year     int NOT NULL,
  vintage         date NOT NULL,
  submission_period text,
  is_partial_year boolean NOT NULL DEFAULT false,
  population      int NOT NULL DEFAULT 0,   -- accounts in scope of the test
  exceptions      int NOT NULL DEFAULT 0,
  exposure        numeric(20,2) NOT NULL DEFAULT 0,
  population_amount numeric(20,2) NOT NULL DEFAULT 0,
  ran_at          timestamptz NOT NULL DEFAULT now(),
  UNIQUE (load_id, test_code, fiscal_year)
);
CREATE INDEX IF NOT EXISTS dm_sbr_run_hist_idx ON dm_sbr_run (test_code, fiscal_year, ran_at DESC);

CREATE TABLE IF NOT EXISTS dm_sbr_exception (
  id              bigserial PRIMARY KEY,
  load_id         bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  test_code       text NOT NULL REFERENCES dm_sbr_test(code) ON DELETE CASCADE,
  fiscal_year     int NOT NULL,
  case_key        text NOT NULL,
  treasury_account text NOT NULL,
  account_name    text,
  agency_code     text,
  fund_life       text,
  bpoa            int,
  epoa            int,
  exposure        numeric(20,2) NOT NULL DEFAULT 0,
  observed        numeric(20,2),
  expected        numeric(20,2),
  detail          text NOT NULL,       -- one sentence naming the figures
  evidence_json   text NOT NULL,       -- the source values the sentence rests on
  UNIQUE (load_id, test_code, fiscal_year, treasury_account)
);
CREATE INDEX IF NOT EXISTS dm_sbr_exception_case_idx ON dm_sbr_exception (load_id, case_key);

-- Population confidence (WP3). Computed before any test runs, because a test
-- over a population that cannot be shown complete proves nothing.
CREATE TABLE IF NOT EXISTS dm_sbr_confidence (
  id              bigserial PRIMARY KEY,
  load_id         bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year     int NOT NULL,
  metric_key      text NOT NULL,
  metric_label    text NOT NULL,
  value_pct       numeric(9,4),
  numerator       numeric(20,2),
  denominator     numeric(20,2),
  detail          text NOT NULL,
  is_blocking     boolean NOT NULL DEFAULT false,
  sort_order      int NOT NULL DEFAULT 100,
  UNIQUE (load_id, fiscal_year, metric_key)
);

-- The risk-scored queue. DERIVED: replaced on every load.
CREATE TABLE IF NOT EXISTS dm_sbr_case (
  id              bigserial PRIMARY KEY,
  load_id         bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  case_key        text NOT NULL,
  fiscal_year     int NOT NULL,
  treasury_account text NOT NULL,
  account_name    text,
  federal_account text,
  agency_code     text,
  agency_name     text,
  fund_life       text,
  bpoa            int,
  epoa            int,
  obligations     numeric(20,2) NOT NULL DEFAULT 0,
  total_resources numeric(20,2) NOT NULL DEFAULT 0,
  exception_count int NOT NULL DEFAULT 0,
  test_codes      text NOT NULL,
  max_severity    text NOT NULL,
  exposure        numeric(20,2) NOT NULL DEFAULT 0,
  risk_score      numeric(6,2) NOT NULL DEFAULT 0,
  tier            int NOT NULL,
  recurrence_years int NOT NULL DEFAULT 1,
  anomaly_z       numeric(9,3),
  UNIQUE (load_id, case_key)
);
CREATE INDEX IF NOT EXISTS dm_sbr_case_rank_idx ON dm_sbr_case (load_id, risk_score DESC);

-- Why a case scored what it scored. Without this the score is a number nobody
-- can defend in a conversation with the organisation being asked to act on it.
CREATE TABLE IF NOT EXISTS dm_sbr_case_factor (
  id              bigserial PRIMARY KEY,
  load_id         bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  case_key        text NOT NULL,
  factor          text NOT NULL,
  points          numeric(6,2) NOT NULL,
  max_points      numeric(6,2) NOT NULL,
  detail          text NOT NULL,
  sort_order      int NOT NULL DEFAULT 100
);
CREATE INDEX IF NOT EXISTS dm_sbr_case_factor_idx ON dm_sbr_case_factor (load_id, case_key, sort_order);

-- ------------------------------------------------------------ user-owned --
-- The load NEVER deletes from the two tables below. A case's workflow state is
-- entered by a person; a load that replaced it would erase the remediation
-- record every time the warehouse refreshed.
CREATE TABLE IF NOT EXISTS dm_sbr_case_state (
  case_key        text PRIMARY KEY,
  state           text NOT NULL DEFAULT 'open'
                  CHECK (state IN ('open','investigating','root_cause_identified',
                                   'corrective_action','evidence_submitted',
                                   'validating','closed','accepted_risk')),
  owner_org       text,
  owner_role      text,
  root_cause      text,
  corrective_action text,
  due_date        date,
  remediated_at   timestamptz,
  closed_at       timestamptz,
  note            text,
  updated_at      timestamptz NOT NULL DEFAULT now(),
  updated_by      text NOT NULL DEFAULT 'unattributed'
);

CREATE TABLE IF NOT EXISTS dm_sbr_case_event (
  id              bigserial PRIMARY KEY,
  case_key        text NOT NULL,
  seq             int NOT NULL,
  kind            text NOT NULL,      -- state | action | evidence | note
  action_code     text,
  actor           text NOT NULL DEFAULT 'unattributed',
  model_link      text,               -- which model link drafted it, when one did
  summary         text NOT NULL,
  payload         text,               -- the artifact, as stored
  created_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (case_key, seq)
);
CREATE INDEX IF NOT EXISTS dm_sbr_case_event_idx ON dm_sbr_case_event (case_key, seq DESC);

-- ===========================================================================
-- Fund distribution and the execution timeline (/execution/timeline).
--
-- Three populations, deliberately three sets of tables. The dated layer is
-- every contract action by FUNDING sub-agency -- the fund holder, and the only
-- place WHS, MDA and SOCOM appear by name in any source on this site. The
-- annual layer is File A at account grain by programme year and appropriation:
-- the whole population, and no within-year timing at all. The modelled layer
-- spreads the second across the months using the first's shape, and it is
-- marked as modelled on every row.
--
-- Merging any two of them would produce a figure that belongs to no file.
-- ===========================================================================

-- The appropriation calendar. Curated, cited, and loaded from
-- database/seed_approp_calendar.json. Day counts are NOT stored: they are
-- derived in SQL from these dates, so the arithmetic on the page cannot drift
-- away from the dates it is drawn from.
CREATE TABLE IF NOT EXISTS dm_approp_event (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year   int  NOT NULL,
  event_kind    text NOT NULL,   -- shutdown | cr | cr_extension | enactment | full_year_cr
  start_date    date NOT NULL,
  end_date      date,            -- null on a point event (an enactment)
  public_law    text,
  title         text NOT NULL,
  basis         text NOT NULL,   -- reported (the cited document states it) | derived
  citation      text,
  note          text
);
CREATE INDEX IF NOT EXISTS dm_approp_event_idx
  ON dm_approp_event (load_id, fiscal_year, start_date);

-- OBSERVED, DATED. Contract actions by fiscal month. `is_observed` is false for
-- every month past the reporting frontier: those months are not zero, they are
-- unreported, and a chart that draws them as zero runs the curve flat.
CREATE TABLE IF NOT EXISTS dm_timeline_month (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year   int  NOT NULL,
  fy_month      int  NOT NULL,   -- 1 = October
  month_label   text NOT NULL,
  dimension     text NOT NULL,   -- total | fund_holder
  dim_key       text NOT NULL,
  dim_label     text NOT NULL,
  obligation    numeric(20,2) NOT NULL DEFAULT 0,
  action_count  int  NOT NULL DEFAULT 0,
  cum_obligation numeric(20,2) NOT NULL DEFAULT 0,
  share_pct     numeric(12,4) NOT NULL DEFAULT 0,
  is_observed   boolean NOT NULL DEFAULT true
);
CREATE INDEX IF NOT EXISTS dm_timeline_month_idx
  ON dm_timeline_month (load_id, dimension, dim_key, fiscal_year, fy_month);

-- One row per fund holder per year. `pre_enactment_pace_index` is the measure
-- the page is built on: the average month before the full-year act divided by
-- the year's own average month. A raw pre-enactment SHARE is not comparable
-- between years, because the years differ in how long the continuing resolution
-- ran and, for a year in progress, in how many months are observed at all.
CREATE TABLE IF NOT EXISTS dm_timeline_holder (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year   int  NOT NULL,
  dim_key       text NOT NULL,
  dim_label     text NOT NULL,
  fy_obligation numeric(20,2) NOT NULL DEFAULT 0,
  actions       int  NOT NULL DEFAULT 0,
  months_observed int NOT NULL DEFAULT 0,
  is_complete_year boolean NOT NULL DEFAULT false,
  q1_share_pct  numeric(12,4),
  sep_share_pct numeric(12,4),
  pre_enactment_share_pct numeric(12,4),
  pre_enactment_months    int,
  pre_enactment_pace_index numeric(12,4),
  enacted_month int,
  cr_days       int,
  lapse_days    int NOT NULL DEFAULT 0,
  UNIQUE (load_id, fiscal_year, dim_key)
);

-- OBSERVED, ANNUAL. File A at account grain, rolled to programme year x colour
-- of money x agency. `is_current_year` is programme year = fiscal year: the
-- year's own appropriation, which is the only cut on which two fiscal years are
-- comparable. A fiscal year's file holds every programme year still executing
-- in it, and a rate that mixes them answers nothing a programme office asks.
CREATE TABLE IF NOT EXISTS dm_timeline_annual (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year   int  NOT NULL,
  program_year  int,             -- null is no-year money, and nothing else
  appropriation text NOT NULL,
  agency_code   text NOT NULL,
  agency_name   text,
  is_current_year boolean NOT NULL DEFAULT false,
  accounts      int  NOT NULL DEFAULT 0,
  resources     numeric(20,2) NOT NULL DEFAULT 0,
  obligations   numeric(20,2) NOT NULL DEFAULT 0,
  unobligated   numeric(20,2) NOT NULL DEFAULT 0,
  outlays       numeric(20,2) NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS dm_timeline_annual_idx
  ON dm_timeline_annual (load_id, fiscal_year, is_current_year, appropriation);

-- The one place the dated layer and the colour of money meet, and it is a
-- SAMPLE. A contract action names exactly one Treasury account on 8.5% to 23.0%
-- of its dollars depending on the year, so `coverage_pct` rides on every row
-- and the page reads shape within a year and never level across years. It is
-- never a denominator.
CREATE TABLE IF NOT EXISTS dm_timeline_cy_month (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year   int  NOT NULL,
  fy_month      int  NOT NULL,
  month_label   text NOT NULL,
  appropriation text NOT NULL,
  obligation    numeric(20,2) NOT NULL DEFAULT 0,
  share_pct     numeric(12,4) NOT NULL DEFAULT 0,
  sample_obligation numeric(20,2) NOT NULL DEFAULT 0,
  coverage_pct  numeric(12,4) NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS dm_timeline_cy_month_idx
  ON dm_timeline_cy_month (load_id, fiscal_year, appropriation, fy_month);

-- What each layer can see, measured rather than asserted, so the copy on the
-- page cannot drift away from it.
CREATE TABLE IF NOT EXISTS dm_timeline_coverage (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year   int  NOT NULL,
  measure_key   text NOT NULL,
  measure_label text NOT NULL,
  numerator     numeric(20,2) NOT NULL DEFAULT 0,
  denominator   numeric(20,2) NOT NULL DEFAULT 0,
  pct           numeric(12,4) NOT NULL DEFAULT 0,
  note          text,
  UNIQUE (load_id, fiscal_year, measure_key)
);

-- MODELLED. Nothing in this table is a measurement and nothing in it may be
-- summed into a figure drawn from the two tables above. Complete years only:
-- File B's figure for a year in progress is period-to-date at one submission
-- and the contract shape stops at the reporting frontier, so spreading the
-- first across the second produces a monthly figure that belongs to neither.
CREATE TABLE IF NOT EXISTS dm_timeline_model (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year   int  NOT NULL,
  fy_month      int  NOT NULL,
  month_label   text NOT NULL,
  appropriation text NOT NULL,
  agency_code   text NOT NULL,
  agency_name   text,
  modelled_obligation numeric(20,2) NOT NULL DEFAULT 0,
  annual_obligation   numeric(20,2) NOT NULL DEFAULT 0,
  personnel_share_pct numeric(12,4) NOT NULL DEFAULT 0,
  personnel_share_basis text,      -- detail | median | none
  shape_source  text NOT NULL,     -- Army | Navy | Air Force | Department
  method        text NOT NULL
);
CREATE INDEX IF NOT EXISTS dm_timeline_model_idx
  ON dm_timeline_model (load_id, fiscal_year, appropriation, fy_month);

CREATE TABLE IF NOT EXISTS dm_timeline_trend (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year   int  NOT NULL,
  metric_key    text NOT NULL,
  metric_label  text NOT NULL,
  value         numeric(20,4),
  unit          text NOT NULL,     -- usd | pct | index
  cr_days       int,
  lapse_days    int NOT NULL DEFAULT 0,
  enacted_day_of_fy int,
  months_observed int NOT NULL DEFAULT 0,
  is_complete_year boolean NOT NULL DEFAULT false,
  UNIQUE (load_id, fiscal_year, metric_key)
);

-- A fund holder that appears in the contract file but is not funded by the
-- Department of Defense Appropriations Act -- the Corps of Engineers civil
-- program, Veterans Affairs, the exchange services -- has its money on a
-- different bill with a different calendar. Its obligations are carried,
-- because the money is real; its pace against the DEFENSE enactment date is
-- withheld, because that date does not govern it. Nullable and defaulted: the
-- table is not empty when this column arrives.
ALTER TABLE dm_timeline_holder ADD COLUMN IF NOT EXISTS in_defense_bill boolean NOT NULL DEFAULT true;

-- ===========================================================================
-- The funds-distribution chain and the execution lag (/execution/chain).
--
-- The unit of analysis is (fiscal year x component x colour of money) for the
-- year's OWN appropriation -- programme year equal to fiscal year -- because a
-- fiscal year's File A holds every programme year still executing in it and a
-- lag measured across that mixture answers nothing.
--
-- What is measured and what is not, because the whole integrity of the page is
-- this distinction:
--   MEASURED, COMPLETE  File A and File B. Budget authority, resources,
--                       obligations, outlays, by object class. Every dollar, and
--                       one submission a fiscal year, so no within-year timing.
--   MEASURED, DATED     the enactment, continuing-resolution and lapse dates.
--   MEASURED, CENSORED  the execution ramp, from contract action dates against
--                       accounts. An UPPER BOUND on how early money moved: only
--                       1-6% of current-year dollars name their account.
--   DERIVED             the authority step function. Both endpoints are File A
--                       figures; only the shape between them is the CR rule.
--   ASSUMED             the interior of the distribution chain. Apportionment,
--                       allocation, allotment and sub-allotment appear in NO
--                       public file. Only the endpoints are observed.
-- Nothing assumed is ever added to anything measured.
-- ===========================================================================

CREATE TABLE IF NOT EXISTS dm_chain_unit (
  id             bigserial PRIMARY KEY,
  load_id        bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year    int  NOT NULL,
  agency_code    text NOT NULL,
  agency_name    text,
  appropriation  text NOT NULL,
  fund_life      text,
  accounts       int  NOT NULL DEFAULT 0,
  ba_appropriated numeric(20,2) NOT NULL DEFAULT 0,
  resources      numeric(20,2) NOT NULL DEFAULT 0,
  obligations    numeric(20,2) NOT NULL DEFAULT 0,
  outlays        numeric(20,2) NOT NULL DEFAULT 0,
  unobligated    numeric(20,2) NOT NULL DEFAULT 0,
  UNIQUE (load_id, fiscal_year, agency_code, appropriation)
);

-- The authority step function: when the unit had money, and how much.
-- `state` is lapse | cr | enacted and they are not interchangeable. Under a
-- lapse there is no authority at all; under a continuing resolution there is
-- authority at the PRIOR year's annualised rate; at enactment the account
-- carries its own enacted amount for the first time.
CREATE TABLE IF NOT EXISTS dm_chain_authority (
  id             bigserial PRIMARY KEY,
  load_id        bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year    int  NOT NULL,
  agency_code    text NOT NULL,
  appropriation  text NOT NULL,
  seq            int  NOT NULL,
  event_date     date NOT NULL,
  day_of_fy      int  NOT NULL,
  state          text NOT NULL,
  authority_available numeric(20,2) NOT NULL DEFAULT 0,
  basis          text NOT NULL,      -- measured | derived
  public_law     text,
  note           text
);
CREATE INDEX IF NOT EXISTS dm_chain_authority_idx
  ON dm_chain_authority (load_id, fiscal_year, agency_code, appropriation, seq);

-- Execution timing by TYPE OF EXECUTION (object class major group).
-- d10/d50/d90 are the day of fiscal year by which that share of the cell's own
-- observed obligation had been made. The FIRST action is carried too, but it is
-- not the measure: at appropriation scale something obligates on 1 October every
-- year, so the first action is identical in a year enacted in December and a
-- year that opened with a 43-day lapse. The centre of mass moves.
-- *_cmp are the same quantiles over `cmp_day`, the shortest window any year of
-- that cell reaches, so the years compare like with like.
CREATE TABLE IF NOT EXISTS dm_chain_first (
  id             bigserial PRIMARY KEY,
  load_id        bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year    int  NOT NULL,
  agency_code    text NOT NULL,
  appropriation  text NOT NULL,
  oc_group       text NOT NULL,
  oc_label       text NOT NULL,
  first_date     date,
  day_of_fy      int,
  d10_day        int,
  d50_day        int,
  d90_day        int,
  observed_to_day int,
  cmp_day        int,
  d10_cmp        int,
  d50_cmp        int,
  cmp_amount     numeric(20,2) NOT NULL DEFAULT 0,
  cmp_years      int NOT NULL DEFAULT 0,
  d50_from_enactment int,
  days_from_enactment int,
  actions        int NOT NULL DEFAULT 0,
  sample_amount  numeric(20,2) NOT NULL DEFAULT 0,
  positive_amount numeric(20,2) NOT NULL DEFAULT 0,
  oc_from_file_pct numeric(12,4),
  basis          text NOT NULL
);
CREATE INDEX IF NOT EXISTS dm_chain_first_idx
  ON dm_chain_first (load_id, fiscal_year, agency_code, appropriation, oc_group);

-- The complete dimensional table: object class within component and colour of
-- money, from File B. This is every dollar, and it carries no timing.
CREATE TABLE IF NOT EXISTS dm_chain_oc (
  id             bigserial PRIMARY KEY,
  load_id        bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year    int  NOT NULL,
  agency_code    text NOT NULL,
  appropriation  text NOT NULL,
  oc_group       text NOT NULL,
  oc_label       text NOT NULL,
  funding_source text,
  rows           int NOT NULL DEFAULT 0,
  obligations    numeric(20,2) NOT NULL DEFAULT 0,
  outlays        numeric(20,2) NOT NULL DEFAULT 0,
  undelivered    numeric(20,2) NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS dm_chain_oc_idx
  ON dm_chain_oc (load_id, fiscal_year, agency_code, appropriation, oc_group);

-- The chain, one row per step. `basis` is measured on the two endpoints and
-- assumption on every step between them, and `applicable` is false where the
-- residual is zero or negative -- which happens whenever execution was already
-- running before that authority arrived, on the continuing resolution or on
-- carried-in balances. That is a finding, not a number to floor and forget.
CREATE TABLE IF NOT EXISTS dm_chain_lag (
  id             bigserial PRIMARY KEY,
  load_id        bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year    int  NOT NULL,
  agency_code    text NOT NULL,
  appropriation  text NOT NULL,
  step_key       text NOT NULL,
  step_label     text NOT NULL,
  step_detail    text,
  authority      text,
  days           numeric(12,2) NOT NULL DEFAULT 0,
  basis          text NOT NULL,      -- measured | assumption
  profile        text,               -- operating | investment
  profile_label  text,
  profile_note   text,
  share_pct      numeric(12,2),
  applicable     boolean NOT NULL DEFAULT true,
  residual_days  int,
  total_days     int,
  authority_day_of_fy int,
  gap_to_authority int,
  d10_day        int,
  d50_day        int,
  d90_day        int,
  sample_amount  numeric(20,2) NOT NULL DEFAULT 0,
  sample_actions int NOT NULL DEFAULT 0,
  first_action_day int,
  enacted_day_of_fy int,
  first_obligation_date date,
  first_oc_group text,
  first_oc_label text
);
CREATE INDEX IF NOT EXISTS dm_chain_lag_idx
  ON dm_chain_lag (load_id, fiscal_year, agency_code, appropriation, step_key);

-- What a continuing resolution actually costs in execution time, measured from
-- this Department's own six years rather than asserted. Theil-Sen rather than
-- least squares: with five or six observations one unusual year sets an OLS
-- slope, and FY2025 (a full-year CR) and FY2026 (two lapses) are both unusual.
CREATE TABLE IF NOT EXISTS dm_chain_sensitivity (
  id             bigserial PRIMARY KEY,
  load_id        bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  agency_code    text NOT NULL,
  agency_name    text,
  appropriation  text NOT NULL,
  metric         text NOT NULL,      -- d10 | d50
  profile        text,
  comparison_window_days int NOT NULL DEFAULT 0,
  years          int NOT NULL DEFAULT 0,
  slope_days_per_cr_day numeric(14,4),
  days_per_30_cr_days   numeric(14,2),
  observations   text,               -- json: the points the slope was taken over
  UNIQUE (load_id, agency_code, appropriation, metric)
);

-- ===========================================================================
-- Chain enhancements: rollup levels, the process model, pattern discovery and
-- the legislative gates.
-- ===========================================================================

-- A unit is now one of three levels. `cell` is one component's one colour of
-- money; `component` is that component across all of them; `department` is the
-- whole of it. Every measure is additive across File A accounts, so a rollup is
-- a sum and never an average of ratios.
ALTER TABLE dm_chain_unit ADD COLUMN IF NOT EXISTS level text NOT NULL DEFAULT 'cell';

-- The chain rows carry a PROCESS MODEL rather than a share of a residual. The
-- model is built from its own inputs -- who does each step and what governs the
-- clock -- and is never re-fitted to the observation; `verdict` reports how the
-- two compare. Two chains run in every year: `mode` says which this row belongs
-- to. Under a continuing resolution OMB has apportioned automatically, so the
-- four steps from the component's request to OUSD(C) recording the position do
-- not run; after a full-year act the whole chain runs from the enactment date.
ALTER TABLE dm_chain_lag ADD COLUMN IF NOT EXISTS level text NOT NULL DEFAULT 'cell';
ALTER TABLE dm_chain_lag ADD COLUMN IF NOT EXISTS actor text;
ALTER TABLE dm_chain_lag ADD COLUMN IF NOT EXISTS applies boolean NOT NULL DEFAULT true;
ALTER TABLE dm_chain_lag ADD COLUMN IF NOT EXISTS min_days int;
ALTER TABLE dm_chain_lag ADD COLUMN IF NOT EXISTS likely_days int;
ALTER TABLE dm_chain_lag ADD COLUMN IF NOT EXISTS max_days int;
ALTER TABLE dm_chain_lag ADD COLUMN IF NOT EXISTS mode text;
ALTER TABLE dm_chain_lag ADD COLUMN IF NOT EXISTS anchor_day int;
ALTER TABLE dm_chain_lag ADD COLUMN IF NOT EXISTS anchor_label text;
ALTER TABLE dm_chain_lag ADD COLUMN IF NOT EXISTS model_min int;
ALTER TABLE dm_chain_lag ADD COLUMN IF NOT EXISTS model_likely int;
ALTER TABLE dm_chain_lag ADD COLUMN IF NOT EXISTS model_max int;
ALTER TABLE dm_chain_lag ADD COLUMN IF NOT EXISTS reg_ceiling_days int;
ALTER TABLE dm_chain_lag ADD COLUMN IF NOT EXISTS observed_gap int;
ALTER TABLE dm_chain_lag ADD COLUMN IF NOT EXISTS verdict text;
ALTER TABLE dm_chain_lag ADD COLUMN IF NOT EXISTS excess_days int;
ALTER TABLE dm_chain_lag ADD COLUMN IF NOT EXISTS post_enactment_d10 int;

-- What shapes execution comes in, discovered from the shapes rather than
-- assigned in advance. Deterministic k-means over each unit-year's cumulative
-- monthly share, cut to the same-point window so a live year observed for fewer
-- days does not cluster as front-loaded merely for stopping sooner. The centroid
-- rides on the row: an archetype whose centroid cannot be inspected is a label,
-- not a finding.
CREATE TABLE IF NOT EXISTS dm_chain_archetype (
  id             bigserial PRIMARY KEY,
  load_id        bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year    int  NOT NULL,
  agency_code    text NOT NULL,
  appropriation  text NOT NULL,
  archetype_key  text NOT NULL,
  archetype_label text NOT NULL,
  cluster        int  NOT NULL,
  cluster_size   int  NOT NULL DEFAULT 0,
  shape_json     text NOT NULL,
  centroid_json  text NOT NULL,
  half_by_month  int,
  window_days    int,
  UNIQUE (load_id, fiscal_year, agency_code, appropriation)
);

-- A unit-year against its OWN prior years, never against a Department average:
-- these categories differ by three orders of magnitude and a shared threshold
-- only ever selects the largest of them. `sample_amount` and
-- `prior_median_amount` ride on the row because a cell whose dated sample
-- collapsed shifts its own median for reasons that are nothing to do with
-- execution, and a deviation published without its sample size invites exactly
-- that misreading.
CREATE TABLE IF NOT EXISTS dm_chain_anomaly (
  id             bigserial PRIMARY KEY,
  load_id        bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year    int  NOT NULL,
  agency_code    text NOT NULL,
  appropriation  text NOT NULL,
  metric         text NOT NULL,
  value          numeric(12,2),
  baseline       numeric(12,2),
  deviation      numeric(12,4),
  baseline_years int  NOT NULL DEFAULT 0,
  direction      text,
  window_days    int,
  sample_amount  numeric(20,2),
  prior_median_amount numeric(20,2),
  headline       text NOT NULL,
  method         text NOT NULL
);
CREATE INDEX IF NOT EXISTS dm_chain_anomaly_idx
  ON dm_chain_anomaly (load_id, fiscal_year, agency_code, appropriation);

-- Conditions in appropriations law and the joint explanatory statements that
-- stand between an appropriation and an obligation.
--
-- Two kinds, never merged. `bars_obligation` true is a BAR: the money cannot be
-- touched until the condition is met. False is a reporting direction, which is a
-- burden on the Department but does not on its own words withhold the funds.
-- Reading every congressional direction as a bar overstates the constraint; it
-- is the commonest error in this area and the column exists to prevent it.
--
-- `is_verbatim` says whether `requirement` is the published text or a
-- description of it, because a paraphrase presented as a quote is a different
-- kind of claim. Scope is MEASURED from File A where a Treasury account carries
-- the gate, and left null where it does not.
CREATE TABLE IF NOT EXISTS dm_legislative_gate (
  id               bigserial PRIMARY KEY,
  load_id          bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  fiscal_year      int,
  gate_key         text NOT NULL,
  gate_type        text NOT NULL,
  scope_label      text NOT NULL,
  treasury_account text,
  days             int,
  bars_obligation  boolean NOT NULL DEFAULT false,
  is_verbatim      boolean NOT NULL DEFAULT false,
  requirement      text NOT NULL,
  citation         text,
  authority        text,
  note             text,
  scope_ba         numeric(20,2),
  scope_resources  numeric(20,2),
  scope_obligations numeric(20,2),
  scope_years      text,
  scope_basis      text
);
CREATE INDEX IF NOT EXISTS dm_legislative_gate_idx
  ON dm_legislative_gate (load_id, fiscal_year, gate_type);

-- The points an anomaly's baseline was taken over, so CHN-09 can recompute the
-- median without sharing code with the extract that published it. Medianing the
-- SCORED rows instead would median an incomplete set: a unit's earliest years
-- have too little history to score and never appear as rows of their own, yet
-- they are part of the baseline every later year is measured against.
ALTER TABLE dm_chain_anomaly ADD COLUMN IF NOT EXISTS prior_values text;

-- A sensitivity row is a slope over one of three populations. The rollups must
-- not share a ranking with the cells: a reader comparing "Army, all colours"
-- against "Army, operation and maintenance" would be comparing a set against one
-- of its own members.
ALTER TABLE dm_chain_sensitivity ADD COLUMN IF NOT EXISTS level text NOT NULL DEFAULT 'cell';

-- ---------------------------------------------------------------------------
-- The research paper (/research)
-- ---------------------------------------------------------------------------
-- The paper's prose lives in database/seed_research.json and contains NO
-- NUMBERS. Every figure in it is a {placeholder} resolved at extract time from
-- the same staged extracts the rest of the site publishes, and RES-01 fails the
-- load where one does not resolve. That split is the whole point of these three
-- tables: an argument that cannot silently drift away from the evidence it
-- rests on, because the number is never typed into the sentence.
--
-- `placeholders` on a finding is the JSON array of evidence keys its own prose
-- consumes, carried on the row so the control can check the join without
-- re-parsing the sentence.
CREATE TABLE IF NOT EXISTS dm_research_finding (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  finding_key   text NOT NULL,
  sort_order    int  NOT NULL DEFAULT 0,
  title         text NOT NULL,
  claim         text NOT NULL,
  so_what       text NOT NULL,
  falsifier     text NOT NULL,
  confidence    text NOT NULL,
  source_pages  text,
  placeholders  text
);
CREATE INDEX IF NOT EXISTS dm_research_finding_idx
  ON dm_research_finding (load_id, sort_order);

-- A recommendation names exactly one finding. `because_finding` is a foreign
-- key in intent rather than in the schema, because the load stages both tables
-- inside one transaction; RES-01 enforces it after the insert. A recommendation
-- that cannot name a finding is an opinion, and this site does not publish those
-- beside measurements without saying which is which.
CREATE TABLE IF NOT EXISTS dm_research_recommendation (
  id              bigserial PRIMARY KEY,
  load_id         bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  rec_key         text NOT NULL,
  audience        text NOT NULL,
  sort_order      int  NOT NULL DEFAULT 0,
  title           text NOT NULL,
  action          text NOT NULL,
  because_finding text NOT NULL,
  cost            text,
  measure         text,
  authority       text,
  horizon         text
);
CREATE INDEX IF NOT EXISTS dm_research_recommendation_idx
  ON dm_research_recommendation (load_id, audience, sort_order);

-- One resolved figure. `value` is the number as extracted and `display` is how
-- the paper prints it; both are stored because a reader who wants to check the
-- rounding should not have to take the printed string on trust. `value` is null
-- where the figure is a label rather than a quantity.
CREATE TABLE IF NOT EXISTS dm_research_evidence (
  id            bigserial PRIMARY KEY,
  load_id       bigint NOT NULL REFERENCES dm_load(id) ON DELETE CASCADE,
  evidence_key  text NOT NULL,
  value         numeric(24,4),
  display       text NOT NULL,
  unit          text NOT NULL,
  label         text NOT NULL,
  source        text NOT NULL,
  fiscal_year   int
);
CREATE INDEX IF NOT EXISTS dm_research_evidence_idx
  ON dm_research_evidence (load_id, evidence_key);
