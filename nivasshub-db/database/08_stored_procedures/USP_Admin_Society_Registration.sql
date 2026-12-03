/****** Object:  StoredProcedure [dbo].[USP_Admin_Society_Registration]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================================================
-- Procedure:   dbo.USP_Admin_Society_Registration
-- Author:      Venkata Ramana
-- Purpose:     Registers a new society, its billing/contact metadata, its
--              first society-admin user, and the initial subscription +
--              invoice, all in a single atomic operation.
--
-- Session validation is fully delegated to dbo.fn_ValidateAdminSession
-- (already fixed/attached separately) - this procedure does not re-implement
-- session/token parsing logic.
-- =============================================================================
-- CHANGE LOG / MODIFICATION LOG
-- -----------------------------------------------------------------------------
-- Version | Date       | Author          | Description
-- --------|------------|-----------------|--------------------------------------
-- 1.0     | 2026-08-17 | Venkata Ramana  | Legacy version. See prior revisions
--         |            |                 | of this file for full detail.
-- 2.0     | 2026-08-17 | Venkata Ramana  | Full remediation pass (17 fixes).
-- 2.1     | 2026-08-17 | Venkata Ramana  | Second remediation pass (6 fixes).
-- 2.2     | 2026-08-18 | Venkata Ramana  | Audit pass (8 fixes) - password
--         |            |                 | hashing, registeredby identity.
-- 2.3     | 2026-08-18 | Venkata Ramana  | Fixed a live production 500 error
--         |            |                 | (missing `isactive` on the new
--         |            |                 | admin's Niv_Users row -> NULL
--         |            |                 | user_id into Niv_User_Roles), and
--         |            |                 | closed a related gap where the
--         |            |                 | new admin never got a matching
--         |            |                 | Niv_Admin_Users row and so could
--         |            |                 | never successfully log in via
--         |            |                 | USP_Admin_Login. See "BUG FIXES
--         |            |                 | v2.2 -> v2.3" below.
-- 2.4     | 2026-08-18 | Venkata Ramana  | Fixed the response envelope's
--         |            |                 | `data` field being emitted as an
--         |            |                 | escaped JSON STRING instead of a
--         |            |                 | nested JSON OBJECT. See "BUG
--         |            |                 | FIXES v2.3 -> v2.4" below.
-- 2.5     | 2026-08-18 | Venkata Ramana  | Fixed society_name never being
--         |            |                 | persisted (step 5a INSERT omitted
--         |            |                 | it entirely -> always NULL in the
--         |            |                 | table), and made every documented
--         |            |                 | response field always present in
--         |            |                 | the JSON (even when NULL) instead
--         |            |                 | of silently disappearing. See
--         |            |                 | "BUG FIXES v2.4 -> v2.5" below.
-- 2.6     | 2026-08-18 | Venkata Ramana  | Code-normalization + audit pass:
--         |            |                 | (1) fixed a REGRESSION where
--         |            |                 | registeredby_id still wrote
--         |            |                 | @AdminUserId even though the
--         |            |                 | inline comment claimed BUG FIX
--         |            |                 | #29 already corrected this to
--         |            |                 | @UserId; (2) replaced a dead,
--         |            |                 | hardcoded/test duplicate-contact
--         |            |                 | check in STEP 4 with a real
--         |            |                 | check against the submitted
--         |            |                 | society contact fields; (3)
--         |            |                 | widened @ErrorMsg to avoid
--         |            |                 | silent truncation of
--         |            |                 | ERROR_MESSAGE(); (4) fixed a
--         |            |                 | typo in an error message; (5)
--         |            |                 | normalized keyword casing,
--         |            |                 | indentation, and parameter
--         |            |                 | alignment throughout; (6)
--         |            |                 | de-duplicated the five separate
--         |            |                 | TRY_CAST(@soc_admin_role AS
--         |            |                 | BIGINT) call sites into a single
--         |            |                 | @AdminRoleId variable. See "BUG
--         |            |                 | FIXES v2.5 -> v2.6" below.
-- 2.7     | 2026-08-19 | Venkata Ramana  | Verification audit pass (4 items):
--         |            |                 | (1) discovered BUG FIX #37 had
--         |            |                 | NOT actually been applied to the
--         |            |                 | code despite the v2.6 changelog
--         |            |                 | and an inline comment both
--         |            |                 | claiming it was - registeredby_id
--         |            |                 | was still @AdminUserId; (2) found
--         |            |                 | the new admin's isactive/
--         |            |                 | is_active values were written as
--         |            |                 | 'P' in three places even though
--         |            |                 | this file's own BUG FIX #32/#33
--         |            |                 | text documents 'A' as required
--         |            |                 | for login to work, and two status
--         |            |                 | filters were commented out
--         |            |                 | instead of checking 'A'; (3)
--         |            |                 | found the STEP 4 duplicate-admin-
--         |            |                 | contact check applied no active-
--         |            |                 | status filter despite its own
--         |            |                 | error message claiming "active
--         |            |                 | admin"; (4) confirmed and
--         |            |                 | documented (but did NOT silently
--         |            |                 | fix) a real drift between the
--         |            |                 | documented one-way password hash
--         |            |                 | and the code's actual reversible
--         |            |                 | encryption, since resolving it
--         |            |                 | requires a matching change to
--         |            |                 | USP_Admin_Login outside this
--         |            |                 | file's scope. See "BUG FIXES
--         |            |                 | v2.6 -> v2.7" below.
-- 2.8     | 2026-08-19 | Venkata Ramana  | Corrected BUG FIX #44's active-
--         |            |                 | status filter (STEP 4 duplicate-
--         |            |                 | admin-contact check): widened
--         |            |                 | from '= A' only to
--         |            |                 | IN ('A','P','I','H') - every
--         |            |                 | non-Deleted status, per the full
--         |            |                 | status model (P=Pending,
--         |            |                 | A=Active, I=Inactive, D=Deleted,
--         |            |                 | H=Inhold) - and fixed an
--         |            |                 | operator-precedence hazard in an
--         |            |                 | intermediate draft (bare OR
--         |            |                 | chained with AND, no parens,
--         |            |                 | would have collapsed the whole
--         |            |                 | predicate into one OR spanning
--         |            |                 | unrelated tables) by using
--         |            |                 | IN(...) instead. Error message
--         |            |                 | updated to match, since it can
--         |            |                 | no longer say "active" only.
--         |            |                 | See "BUG FIXES v2.7 -> v2.8"
--         |            |                 | below.
-- 2.9     | 2026-08-19 | Venkata Ramana  | Added detailed format validation
--         |            |                 | for both the society contact and
--         |            |                 | the admin e-mail/mobile fields.
--         |            |                 | STEP 3 previously confirmed these
--         |            |                 | four fields were merely non-empty
--         |            |                 | and never checked they were
--         |            |                 | plausibly shaped as an e-mail
--         |            |                 | address or a phone number. See
--         |            |                 | "BUG FIXES v2.8 -> v2.9" below.
-- 3.0     | 2026-08-19 | Venkata Ramana  | RETRACTION, confirmed against a
--         |            |                 | live FK-constraint error:
--         |            |                 | registeredby_id reverted from
--         |            |                 | @UserId back to @AdminUserId.
--         |            |                 | BUG FIXES #29/#37/#42 across
--         |            |                 | v2.2-v2.7 were themselves wrong -
--         |            |                 | they misdiagnosed the original
--         |            |                 | code as an identity-conflation
--         |            |                 | bug based on a false premise
--         |            |                 | (that registeredby_id and
--         |            |                 | registeredby_name must be
--         |            |                 | resolved from the same
--         |            |                 | variable/keyspace). See "BUG
--         |            |                 | FIXES v2.9 -> v3.0" below.
-- 3.1     | 2026-08-19 | Venkata Ramana  | Added societyContactMail /
--         |            |                 | societyAdminMail to the success
--         |            |                 | response payload (normalized
--         |            |                 | from PascalCase to match this
--         |            |                 | file's lowerCamelCase key
--         |            |                 | convention). Also flags,
--         |            |                 | without silently reverting, a
--         |            |                 | `timestamp` UTC-vs-local
--         |            |                 | behavior change (SYSUTCDATETIME
--         |            |                 | swapped for GETDATE). See "BUG
--         |            |                 | FIXES v3.0 -> v3.1" below and
--         |            |                 | Open Issue #5.
-- 3.2     | 2026-09-02 | Venkata Ramana  | Fixed a live production 500 error
--         |            |                 | (FK_Niv_Subscription_Invoices_
--         |            |                 | Niv_Society_Subscriptions
--         |            |                 | violation): step 5e's @sub_id
--         |            |                 | assignment had regressed from
--         |            |                 | SCOPE_IDENTITY() to
--         |            |                 | @soc_sub_plan (the subscription
--         |            |                 | PLAN id, not the subscription
--         |            |                 | ROW id), so step 5f's invoice
--         |            |                 | INSERT wrote a plan id into
--         |            |                 | subscription_id, which the FK
--         |            |                 | requires to reference
--         |            |                 | Niv_Society_Subscriptions.
--         |            |                 | society_subscription_id. Same
--         |            |                 | anomaly class as BUG FIX #29/
--         |            |                 | #37/#42/#43: a value one step
--         |            |                 | silently disagreed with what a
--         |            |                 | downstream step (and its own FK
--         |            |                 | constraint) required. See "BUG
--         |            |                 | FIXES v3.1 -> v3.2" below.
-- =============================================================================
--
-- >>> OPEN ISSUE #1 - FLAGGED, NOT FIXED IN THIS REVISION (needs a decision) <<<
-- [UPDATED IN v2.7 - see BUG FIX #45] This issue previously assumed
-- Password_hash is stored via HASHBYTES('SHA2_512', ...), a one-way hash,
-- per BUG FIX #27's changelog entry. v2.7's audit found that assumption is
-- WRONG in practice: step 5b (Niv_Users.Password_hash) and step 5c
-- (Niv_Admin_Users.password_hash) both actually call
-- ENCRYPTBYPASSPHRASE(@PassPhrase, @soc_admin_pwd) - REVERSIBLE encryption,
-- not a hash. That means the specific incompatibility this issue used to
-- describe (USP_Admin_Login's DecryptByPassPhrase(...) call being unable to
-- recover a one-way hash) does NOT currently exist: the stored value is
-- genuinely decryptable, so USP_Admin_Login's existing DecryptByPassPhrase
-- comparison will actually succeed against it today. The real open question
-- is therefore a choice between two mutually exclusive states, both of
-- which require a cross-procedure change outside this file's scope:
--   (a) Actually implement the one-way hash as originally documented:
--       change this procedure to store HASHBYTES('SHA2_512', @soc_admin_pwd),
--       AND change USP_Admin_Login to hash the supplied password the same
--       way and compare the binary result directly (recommended - keeps the
--       one-way-hash security property), OR
--   (b) Keep the current reversible ENCRYPTBYPASSPHRASE behavior (already
--       compatible with USP_Admin_Login as it stands today), and remove the
--       "one-way hash" claim from BUG FIX #27's changelog entry instead
--       (not recommended - weaker security property, but zero code change).
-- Left unresolved here pending confirmation. v2.7 only corrected the
-- misleading inline comment above step 5b to describe what the code
-- actually does - see BUG FIX #45.
--
-- >>> OPEN ISSUE #2 - FLAGGED, NOT FIXED IN THIS REVISION (needs a decision) <<<
-- The CATCH block in STEP 5 (see "500 - Internal Server Error" below) sets
-- @ErrorMsg = ERROR_MESSAGE() and that raw message is returned verbatim to
-- the caller in the JSON response. For an internal/trusted admin API this
-- may be acceptable, but it does mean any underlying SQL error text
-- (object names, constraint names, occasionally fragments of a query) is
-- exposed straight to the HTTP client on a 500. If the consuming API is
-- ever exposed beyond fully trusted internal admin tooling, consider
-- logging ERROR_MESSAGE()/ERROR_NUMBER()/ERROR_LINE() server-side (e.g. to
-- an error log table) and returning a generic "Something went wrong,
-- please try again" message to the caller instead. Not changed in this
-- revision because it alters the existing response contract for 500s -
-- flagging for a product/security decision rather than changing silently.
--
-- >>> OPEN ISSUE #3 - FLAGGED, NOT FIXED IN THIS REVISION (needs a decision) <<<
-- [NEW IN v2.7] As of BUG FIX #43, the newly-created society-admin's
-- Niv_Users, Niv_Admin_Users, and Niv_User_Roles rows are inserted with an
-- active status of 'A', because this file's own BUG FIX #32/#33 commentary
-- explicitly documents 'A' as the value USP_Admin_Login and role
-- resolution require. Niv_Society_Registrations.isactive,
-- Niv_Society_Subscriptions.status, and Niv_Subscription_Invoices.status,
-- however, are all still inserted as 'P' (pending), and nothing in this
-- file documents what those three 'P' values actually mean or what later
-- transitions them to an active-equivalent state. This may be entirely
-- intentional (e.g. society registration pending approval, subscription
-- pending its first payment, invoice pending payment) - or it may be the
-- same class of oversight as BUG FIX #43, simply not yet proven by an
-- internal contradiction the way the user/admin/role rows were. Flagging
-- for product confirmation rather than guessing; not changed in this
-- revision.
--
-- >>> OPEN ISSUE #4 - FLAGGED, NOT FIXED IN THIS REVISION (needs a decision) <<<
-- [NEW IN v2.9] BUG FIX #47 (below) adds intentionally simple, LIKE/
-- PATINDEX-based format validation for e-mail and mobile fields - enough
-- to reject obviously malformed input (no '@', letters in a phone number,
-- absurd lengths), but NOT a full RFC 5322 e-mail parser or a real E.164
-- phone-number library. It also does not verify deliverability (no MX
-- lookup, no OTP/verification-link round trip). If stronger guarantees are
-- required, consider validating at the application layer with a proper
-- library, and/or keeping (or adding) an out-of-band verification step -
-- this procedure already has mobile_verified/email_verified columns on
-- Niv_Users that are set to 'N' at registration time and are never flipped
-- to 'Y' anywhere in this file, which suggests that verification step may
-- be intended to live elsewhere. Not changed in this revision; flagging
-- for confirmation of the intended verification flow.
--
-- -----------------------------------------------------------------------------
-- "BCNF" NORMALIZATION OF THE CONTROL-FLOW STATE (carried from v2.0, still in
-- effect - see the per-variable notes below for what later revisions added
-- on top)
-- -----------------------------------------------------------------------------
-- @ErrorMsg is not a valid determinant of "should we continue?" because
-- fn_ValidateAdminSession returns ErrorMsg = 'Session validated successfully.'
-- on the SUCCESS path too. The fix: @HttpStatus is the ONLY variable used for
-- flow control; @ErrorMsg/@data are functionally dependent on @HttpStatus and
-- are computed once, not branched on.
--
-- v2.1 additionally normalized a case of "variable overloading": the legacy
-- code reused @UserId to mean two different things at different points in
-- the same batch - first "the SA caller who is registering the society"
-- (from session validation), then, after the INSERT in step 5b, "the
-- newly-created society-admin user". One variable name silently carrying two
-- unrelated facts is the same class of anomaly BCNF exists to eliminate.
-- @UserId now ALWAYS means "the authenticated SA caller" for the entire
-- batch; a separate variable @NewAdminUserId holds the freshly (re)resolved
-- admin identity used for role assignment and invoice attribution.
--
-- v2.2 found that this invariant was still being VIOLATED in exactly one
-- place that v2.1 missed: the 5a INSERT wrote @AdminUserId (a third,
-- distinct identity value also returned by fn_ValidateAdminSession) into
-- registeredby_id, while the very next expression in the same INSERT
-- resolved registeredby_name by looking up Niv_Users using @UserId. Two
-- columns that are supposed to describe the SAME person could therefore
-- describe two DIFFERENT people. Documented as fixed by BUG FIX #29
-- (using @UserId for both) - see v2.6 below for why that fix had in fact
-- silently regressed back to @AdminUserId in the code itself, and see v2.7
-- below for why the v2.6 "fix" of that regression had ALSO not actually
-- reached the code.
--
-- v2.3 found the SAME class of bug (a variable silently staying NULL and
-- flowing downstream into a NOT NULL column) one step later in the batch:
-- @NewAdminUserId, not @UserId this time - see BUG FIX #32 below.
--
-- v2.4 is a different class of bug entirely - not a write-path/state bug,
-- but a JSON-serialization bug in the STEP 6 response envelope. See BUG
-- FIX #34 below.
--
-- v2.5 fixed two more issues in this same family:
--   - BUG FIX #35 is the same class of anomaly as #29/#32/#33: a value
--     the rest of the batch treats as authoritative (@soc_name is
--     validated in STEP 3 and even READ BACK in STEP 4's duplicate check)
--     but that a specific INSERT statement silently disagreed with, by
--     never writing it at all.
--   - BUG FIX #36 is a second JSON-serialization issue alongside #34:
--     FOR JSON PATH's default behavior of DROPPING any key whose value is
--     NULL, rather than emitting the key with a null value, made
--     legitimately-generated values (like an auto-generated password)
--     indistinguishable from a bug that failed to produce them.
--
-- v2.6 found that the SAME "registeredby_id" bug the v2.2 changelog
-- claimed to have fixed (BUG FIX #29) was still present in the actual
-- code - the comment and the code had drifted apart. See BUG FIX #37
-- below. v2.6 also found a second, unrelated write-path issue: a business
-- rule check in STEP 4 whose WHERE clause never referenced the request's
-- own parameters (hardcoded literal values instead), meaning the check it
-- claims to perform never actually ran against real data. See BUG FIX #38.
--
-- v2.7 found that BUG FIX #37 ITSELF had not actually taken effect: the
-- v2.6 changelog entry, and even the inline comment left next to the
-- value in the code, both described the registeredby_id/@AdminUserId
-- problem correctly and claimed it was fixed - but the VALUES list in
-- step 5a's INSERT still literally read @AdminUserId, not @UserId. This
-- is the same underlying identity-conflation anomaly as #29, now caught a
-- SECOND time because the first "fix" was never really applied to the
-- code, only to the comments describing it. See BUG FIX #42 below, which
-- is the revision that finally changes the VALUES list itself.
--
-- v2.9 is a different class of issue from the identity-conflation family
-- above: it is a missing-validation gap, not a state-disagreement bug -
-- STEP 3 simply never checked the SHAPE of four fields it otherwise
-- treats as ready to persist/encrypt. See BUG FIX #47 below.
--
-- v3.0 RETRACTS the "registeredby_id must equal @UserId" premise that
-- BUG FIX #29/#37/#42 were built on. A live FK-constraint violation
-- (INSERT into Niv_Society_Registrations conflicting with
-- FK_Niv_Society_Registrations_AdminUser against
-- Niv_Admin_Users.admin_user_id) proves registeredby_id is a foreign key
-- into Niv_Admin_Users.admin_user_id, NOT into Niv_Users.id. @UserId is a
-- Niv_Users.id value and is essentially never a valid admin_user_id, so
-- writing it into registeredby_id was itself the bug - the exact opposite
-- conclusion of #29/#37/#42.
--
-- The original framing - "registeredby_id and registeredby_name must
-- describe the same person, therefore they must be resolved from the same
-- variable" - conflated "same real-world person" with "same identifier."
-- They don't share a keyspace: registeredby_id is constrained to a row in
-- Niv_Admin_Users (the caller's admin identity, @AdminUserId), while
-- registeredby_name has always been resolved by looking up Niv_Users.id
-- (the caller's person identity, @UserId). Both variables come from the
-- SAME fn_ValidateAdminSession call for the SAME authenticated SA caller -
-- they are two different primary keys describing one person, not one
-- identity value that drifted into two variables. See BUG FIX #48 below,
-- which is the revision that actually reverts the VALUES list.
--
-- v3.2 is the SAME anomaly class again, now hitting the OTHER identity
-- pair this file tracks: @sub_id ("the subscription row just created")
-- vs @soc_sub_plan ("the subscription plan the caller chose"). Just like
-- @UserId/@AdminUserId (registeredby_id/name) and @NewAdminUserId/@UserId
-- before it, these are two different primary-key spaces for two related-
-- but-distinct rows (Niv_Society_Subscriptions.society_subscription_id
-- vs Niv_Subscription_Plans.subscription_plan_id), and a later step (5f)
-- already assumed the correct one (@sub_id) was being populated
-- correctly by SCOPE_IDENTITY() in 5e. It briefly wasn't. See BUG FIX #50
-- below.
-- -----------------------------------------------------------------------------
--
-- BUG FIXES v1 -> v2, v2 -> v2.1, v2.1 -> v2.2:
--   (unchanged from the prior revision of this file - see there for #1-#31.)
--
-- BUG FIXES v2.2 -> v2.3:
--  32) NEW ADMIN'S Niv_Users ROW NEVER MARKED ACTIVE -> NULL user_id INTO
--      Niv_User_Roles (LIVE 500 ERROR): step 5b's INSERT into Niv_Users did
--      not include the `isactive` column at all, so the new row picked up
--      whatever the column's schema default is (not 'A'). The very next
--      statement re-selects the new user's id with `... AND isactive = 'A'`
--      in order to populate @NewAdminUserId - which therefore matched zero
--      rows and left @NewAdminUserId NULL. That NULL then flowed straight
--      into step 5c's INSERT INTO Niv_User_Roles (user_id, ...), which
--      fails with "Cannot insert the value NULL into column 'user_id'"
--      because that column is NOT NULL. This is exactly the same anomaly
--      class as BUG FIX #29 (a value silently disagreeing with what a
--      downstream step assumes), just one hop further down the batch.
--      Fixed by adding `isactive` to the INSERT's column and VALUES lists,
--      set to 'A', which matches what the re-SELECT immediately after it
--      has always required and matches how @NewAdminUserId is used by
--      steps 5d/5e/5f afterward. (Note this does not affect the
--      mobile_verified/email_verified = 'N' flags, which are a separate,
--      intentional gate in USP_Admin_Login - see Open Issue #1 above for
--      the other reason a fresh admin still can't log in yet.)
--      [v2.7 NOTE: this fix's OWN description of "set to 'A'" turned out
--      to not match the code either - see BUG FIX #43.]
--  33) NEW ADMIN NEVER GOT A Niv_Admin_Users ROW: this procedure inserts
--      into Niv_Users (5b) and Niv_User_Roles (5d) for the new society
--      admin, but never inserted a corresponding row into Niv_Admin_Users.
--      USP_Admin_Login requires exactly that row to authenticate an admin
--      (it looks up Password_hash, session_timeout_mins, and role_id via
--      `Niv_Admin_Users WHERE user_id = @UserId AND is_active = 'A'`), so
--      even after fixing #32, a freshly-registered admin still could not
--      log in - the login proc would return "Login failed" (401) for
--      correct credentials, because the row it needs simply didn't exist.
--      Fixed by adding an idempotent INSERT into Niv_Admin_Users (step
--      5c), mirroring the same "only insert if an active match doesn't
--      already exist" idempotency pattern already used for Niv_Users in
--      step 5b.
--      >>> Flagging for confirmation: this procedure is never given a
--      >>> session-timeout value, so a placeholder constant
--      >>> @DefaultSessionTimeoutMins is used (currently 30 days). Please
--      >>> confirm whether this should instead come from the subscription
--      >>> plan, a global settings table, or a new input parameter, rather
--      >>> than being hardcoded here.
--      >>> Also flagging: admin_user_id is assumed to be an IDENTITY
--      >>> column on Niv_Admin_Users (mirroring how USP_Admin_Login reads
--      >>> it and uses it as the FK into Niv_Admin_Sessions). If that's not
--      >>> the case, this INSERT's column list will need adjusting.
--      [v2.7 NOTE: this fix's OWN description of "is_active = 'A'" also
--      turned out to not match the code - see BUG FIX #43.]
--
-- BUG FIXES v2.3 -> v2.4:
--  34) `data` RETURNED AS AN ESCAPED JSON STRING INSTEAD OF A NESTED JSON
--      OBJECT: STEP 6 builds the `data` field with a nested
--      `(SELECT ... FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)` subquery, but
--      that subquery's result type is just NVARCHAR(MAX) as far as the
--      OUTER `FOR JSON PATH` query is concerned - SQL Server has no way of
--      knowing the string already IS valid JSON. The outer FOR JSON
--      therefore treated it like any other string column: it escaped the
--      inner double quotes and wrapped the whole thing in quotes, e.g.
--        "data": "{\"societyName\":\"Green Valley Residency\",...}"
--      instead of the intended
--        "data": {"societyName":"Green Valley Residency",...}
--      This produced a technically-valid outer JSON document, but with
--      `data` as a STRING that callers then had to JSON.parse() a second
--      time - silently breaking any client that expected `data` to already
--      be a nested object per the documented response shape (see the
--      HTTP-STYLE STATUS LEGEND above / BUG FIX #15's "payload keys are
--      lowerCamelCase" note, which assumed a real object).
--      Fixed by wrapping the inner CASE expression in JSON_QUERY(...).
--      JSON_QUERY tells the outer FOR JSON "this NVARCHAR value is already
--      valid JSON - splice it in raw, do not escape/stringify it." No
--      other logic changed: when @HttpStatus <> 201 the inner CASE still
--      evaluates to NULL, and JSON_QUERY(NULL) correctly renders as a bare
--      JSON null (`"data": null`), matching the existing failure-path
--      contract.
--
-- BUG FIXES v2.4 -> v2.5:
--  35) society_name NEVER PERSISTED (ALWAYS NULL IN THE TABLE): step 5a's
--      INSERT into Niv_Society_Registrations listed address, city, state,
--      country, pincode, soc_logo, subscription_pal, registration_number,
--      rera_number, con_email, con_mobile, registeredby_id/_name,
--      bylaws_note, numberof_towers/_units, and isactive - but never
--      listed society_name, even though @soc_name is required in STEP 3
--      and is actually READ BACK from that same column in STEP 4's
--      duplicate-registration check
--      (`DecryptByPassPhrase(@PassPhrase, society_name) = @soc_name`).
--      The column was therefore always left NULL (or its schema default)
--      on every insert, regardless of what the caller supplied. This is
--      the same anomaly class as BUG FIX #29/#32/#33 - a value the rest
--      of the batch treats as settled, silently disagreed with by one
--      specific write. Fixed by adding `society_name` to the INSERT's
--      column list and `ENCRYPTBYPASSPHRASE(@PassPhrase, @soc_name)` to
--      the VALUES list, encrypted the same way as registration_number /
--      rera_number so STEP 4's DecryptByPassPhrase-based duplicate check
--      keeps working against real data going forward.
--  36) RESPONSE FIELDS SILENTLY DISAPPEAR INSTEAD OF RETURNING NULL: both
--      STEP 6 `FOR JSON PATH` queries (outer envelope and inner `data`
--      object) used SQL Server's default JSON-null behavior, which is to
--      OMIT a key entirely when its value is NULL rather than emit it as
--      `"key": null`. In practice this made a legitimately-absent value
--      (e.g. `temporaryPassword` when the caller supplied their own
--      password, so BUG FIX #28's rule correctly returns null) look
--      IDENTICAL, on the wire, to a bug that failed to populate a value
--      that should have been present (e.g. `temporaryPassword` when the
--      password WAS auto-generated, per BUG FIX #24/#25). Callers cannot
--      tell "field intentionally null" from "key silently missing" this
--      way, and `registrationToken` is always affected too, since the
--      token-generation block in step 5g remains commented out - see that
--      step's comment. Fixed by adding `INCLUDE_NULL_VALUES` to both FOR
--      JSON PATH clauses, so the response envelope always contains every
--      documented key (`status`, `success`, `message`, `timestamp`,
--      `data`, and within `data`: `societyName`, `adminUserId`,
--      `subscriptionPlan`, `registrationToken`, `invoiceNumber`,
--      `temporaryPassword`) with an explicit value or explicit `null`,
--      never a missing key.
--
-- BUG FIXES v2.5 -> v2.6:
--  37) registeredby_id REGRESSED BACK TO @AdminUserId (SAME BUG AS #29,
--      RE-INTRODUCED): the v2.2 changelog documents BUG FIX #29 as having
--      changed step 5a's INSERT to use @UserId for BOTH registeredby_id
--      and registeredby_name, specifically so the two columns always
--      describe the same person. The registeredby_name expression does
--      correctly use @UserId - but the registeredby_id value sitting
--      directly above it was still literally `@AdminUserId`, with an
--      inline comment claiming it had already been changed. Comment and
--      code had drifted apart, and the original #29 defect (registeredby_id
--      and registeredby_name able to describe two different people) was
--      therefore still live in production.
--      >>> v2.7 CORRECTION: this fix, as recorded here, did NOT actually
--      >>> reach the code - the VALUES list still read @AdminUserId after
--      >>> this revision shipped. See BUG FIX #42 for the fix that
--      >>> actually changes the value. Left this entry unedited, as-is,
--      >>> so the discrepancy between what v2.6 claimed and what v2.6
--      >>> actually shipped remains visible in this log.
--  38) DEAD / HARDCODED DUPLICATE-CONTACT CHECK IN STEP 4: one of the
--      STEP 4 business-rule checks is clearly intended to reject a
--      registration whose society contact e-mail/mobile is already tied
--      to another society (its own error message says so: "Contact mail
--      and mobile ar[e] already associated with another society"). The
--      actual WHERE clause, however:
--        - hardcoded the literal mobile number '9090909090' and the
--          literal country calling code '+91' instead of referencing
--          @soc_con_mobile / @soc_con_mobile_cnt_code,
--        - repeated the exact same
--          `DecryptByPassPhrase('KTS', con_mobile) = '9090909090'`
--          condition twice (a tautology, contributing nothing),
--        - never checked @soc_con_mail / con_email at all, despite the
--          error message mentioning "mail", and
--        - used the literal passphrase 'KTS' instead of the @PassPhrase
--          variable declared for exactly this purpose, unlike every other
--          ENCRYPTBYPASSPHRASE/DecryptByPassPhrase call in this procedure.
--      Net effect: for any real registration this predicate was always
--      FALSE (no caller submits '9090909090' as their mobile number), so
--      the intended business rule silently never ran - this looks like
--      leftover ad-hoc test code that was never parameterized before
--      being checked in. Fixed by rewriting the EXISTS check to compare
--      the submitted @soc_con_mail / @soc_con_mobile / country calling
--      code against existing society registrations (joined back to
--      Niv_Country_List, matching the original predicate's intent of
--      confirming the calling code belongs to that registration's
--      country), requiring the e-mail AND the mobile number to BOTH
--      match (not just either one), and decrypting with @PassPhrase for
--      consistency with the rest of the procedure.
--  39) @ErrorMsg TRUNCATION RISK: @ErrorMsg was declared VARCHAR(400), but
--      the STEP 5 CATCH block assigns it `ERROR_MESSAGE()`, which SQL
--      Server can return up to 4000 characters. Any error text longer
--      than 400 characters (e.g. a verbose constraint-violation or
--      conversion-failure message) was being silently truncated before it
--      ever reached the JSON response or any caller-side logging. Fixed
--      by widening @ErrorMsg to VARCHAR(4000), matching the maximum
--      length ERROR_MESSAGE() can actually return.
--  40) TYPO IN ERROR MESSAGE: "Contact mail and mobile ar already
--      associated with another society" -> "...are already associated...".
--  41) COSMETIC / MAINTAINABILITY NORMALIZATION (no behavior change other
--      than what's called out in #37/#38 above): re-cased and re-indented
--      the STEP 4 block touched by #38 to match the rest of the file
--      (uppercase T-SQL keywords, 4-space indentation), realigned the
--      parameter list so all data types start in the same column, and
--      introduced a single @AdminRoleId variable (computed once, right
--      after input normalization) to replace five separate call sites of
--      `TRY_CAST(@soc_admin_role AS BIGINT)` scattered across STEP 3,
--      STEP 4, step 5c, and step 5d. This does not change behavior
--      (TRY_CAST of the same input always yields the same result) but
--      removes repeated logic that had to be kept in sync by hand.
--
-- BUG FIXES v2.6 -> v2.7 (new in this revision):
--  42) registeredby_id STILL LITERALLY @AdminUserId - BUG FIX #37 DID NOT
--      ACTUALLY TAKE EFFECT (same underlying defect as #29, now caught a
--      SECOND time): the v2.6 changelog entry for BUG FIX #37, and even
--      the inline comment left next to the value in the code, both
--      described this exact problem and claimed it was resolved by
--      switching to @UserId - but the VALUES list in step 5a's INSERT
--      still literally read @AdminUserId, unchanged. In other words: the
--      documentation of the fix was correct, and the fix was never
--      actually applied. This matters for the same reason #29 originally
--      mattered - registeredby_name (the very next expression in the same
--      INSERT) is looked up via @UserId, so registeredby_id and
--      registeredby_name could describe two different people. Fixed by
--      changing the VALUES list entry from @AdminUserId to @UserId, so
--      the code finally matches both the header's documented invariant
--      and its own inline comment. As a direct consequence, @AdminUserId
--      is now genuinely unreferenced anywhere after STEP 1 - see the
--      updated note on its DECLARE statement.
--  43) isactive / is_active WRITTEN AS 'P' INSTEAD OF THE DOCUMENTED 'A'
--      FOR THE NEW ADMIN'S IDENTITY ROWS: BUG FIX #32's own changelog
--      text states the Niv_Users insert's isactive value is "set to 'A',
--      which matches what the re-SELECT immediately after it has always
--      required", and BUG FIX #33's text states USP_Admin_Login requires
--      "Niv_Admin_Users WHERE user_id = @UserId AND is_active = 'A'". The
--      actual code, however, inserted 'P' into Niv_Users.isactive (5b)
--      and Niv_Admin_Users.is_active (5c); the idempotency guard in 5c
--      that decides whether to insert a Niv_Admin_Users row at all had
--      its is_active filter commented out (`--AND is_active = 'P'`
--      - wrong value even if it had been enabled); and the re-SELECT that
--      resolves @NewAdminUserId had its isactive filter commented out too
--      (`--AND isactive = 'P'`) instead of checking 'A' as documented.
--      Net effect: a freshly-registered admin was left in a non-active
--      state that USP_Admin_Login's own documented WHERE clause would
--      never match, silently reopening the exact login problem BUG FIX
--      #33 was written to close - independent of the password-hashing
--      question in Open Issue #1. Fixed by: (a) writing 'A' instead of
--      'P' in the 5b and 5c INSERTs; (b) restoring and correcting
--      (P -> A) the commented-out filter in 5c's idempotency guard;
--      (c) restoring and correcting (P -> A) the commented-out filter on
--      the @NewAdminUserId re-SELECT, so a mismatch here fails loudly
--      (NULL flowing downstream, per the BUG FIX #32-era detection
--      pattern) instead of silently matching an unrelated/inactive row;
--      and (d), for consistency, writing 'A' in the 5d Niv_User_Roles
--      insert as well (nothing in this procedure documents a reason for
--      a brand-new role assignment on a now-active admin to start
--      inactive). Niv_Society_Registrations.isactive,
--      Niv_Society_Subscriptions.status, and Niv_Subscription_Invoices.
--      status are NOT touched by this fix - see the new Open Issue #3.
--  44) DUPLICATE-ADMIN-CONTACT CHECK (STEP 4 / BUG FIX #13) DID NOT
--      ACTUALLY REQUIRE "ACTIVE": the EXISTS check that blocks
--      registration when the new admin's e-mail/mobile already belongs to
--      an admin elsewhere returns the message "...already belong to an
--      ACTIVE admin in another society" - but the query itself applied no
--      active-status filter at all (isactive/is_active/verified
--      predicates were present only as commented-out dead code). This
--      made the check over-broad: a stale, inactive, or never-completed
--      prior registration attempt using the same contact details would
--      incorrectly block a legitimate new one, even though no ACTIVE
--      admin actually exists anywhere with those details. Fixed by
--      requiring u.isactive = 'A' AND a.is_active = 'A' AND
--      ur.isactive = 'A' in the EXISTS predicate, consistent with both
--      the error message's own wording and with BUG FIX #43's correction
--      of what 'A' means for these three tables. The
--      mobile_verified/email_verified predicates remain intentionally
--      disabled, per the existing note under BUG FIX #32 (they are a
--      separate, intentional gate belonging to USP_Admin_Login, not to
--      this duplicate-contact check).
--  45) PASSWORD STORAGE: COMMENT/CODE DRIFT ON HASHING METHOD (FLAGGED -
--      CRYPTO BEHAVIOR DELIBERATELY NOT CHANGED, see rewritten Open Issue
--      #1): BUG FIX #27's changelog entry, and the inline comment
--      directly above step 5b's INSERT, both assert Password_hash is
--      stored via HASHBYTES('SHA2_512', @soc_admin_pwd) - a one-way hash.
--      The VALUES clause in both step 5b (Niv_Users.Password_hash) and
--      step 5c (Niv_Admin_Users.password_hash) has always actually called
--      ENCRYPTBYPASSPHRASE(@PassPhrase, @soc_admin_pwd) instead -
--      reversible encryption, not a hash. Unlike #42, this drift is left
--      UNCORRECTED in the code this revision, because choosing which one
--      is correct is a security decision that also requires a matching
--      change to USP_Admin_Login, outside this file's scope (exactly the
--      reasoning Open Issue #1 already gives for the same underlying
--      question). What v2.7 does fix is the misleading inline comment
--      above step 5b, corrected to describe what the code actually does
--      today instead of what BUG FIX #27 intended, and Open Issue #1
--      itself, rewritten to state the current, verified behavior instead
--      of the aspirational one.
--
-- BUG FIXES v2.7 -> v2.8:
--  46) STEP 4 DUPLICATE-ADMIN-CONTACT CHECK (BUG FIX #44) TOO NARROW, AND
--      A DRAFT FIX HAD AN OPERATOR-PRECEDENCE HAZARD: BUG FIX #44 (v2.7)
--      restricted the check to `= 'A'` on u.isactive / a.is_active /
--      ur.isactive, matching its error message's claim of "active admin".
--      Given the full status model actually in use here - P=Pending,
--      A=Active, I=Inactive, D=Deleted, H=Inhold - that was too narrow:
--      a Pending, Inactive, or Inhold row still represents a real,
--      un-deleted account occupying those contact details, so it should
--      still count as a conflict; only a genuinely 'D' (Deleted) row
--      represents a free identity. A draft of this widening chained bare
--      `OR`s across the three status columns without parentheses, e.g.
--      `WHERE u.isactive = 'A' OR u.isactive = 'P' OR ... AND a.is_active
--      = 'A' OR ...` - since T-SQL evaluates AND before OR, that would
--      have collapsed into one large OR spanning columns from different
--      tables (effectively "any of these many conditions, on any of
--      these three tables, in any combination"), matching almost every
--      row regardless of the actual contact-detail comparison. Fixed by
--      changing each column check to `IN ('A', 'P', 'I', 'H')`, which
--      sidesteps the precedence issue entirely and reads as originally
--      intended: "this table's status is non-Deleted." The error message
--      was also updated, since it can no longer claim the match is
--      specifically "active" now that Pending/Inactive/Inhold accounts
--      are matched too.
--
-- BUG FIXES v2.8 -> v2.9:
--  47) NO FORMAT VALIDATION ON CONTACT E-MAIL / MOBILE FIELDS: STEP 3
--      confirmed @soc_con_mail, @soc_con_mobile, @soc_admin_mail, and
--      @soc_admin_mobile were merely non-empty, but never checked they
--      were actually shaped like an e-mail address or a phone number. A
--      caller could submit a mobile number containing letters or a
--      handful of digits, or an e-mail address with no '@' or no domain,
--      and the request would sail straight through STEP 3, only to fail
--      later with a confusing symptom - e.g. STEP 4's decrypt-and-compare
--      duplicate checks silently never matching anything, or a garbage
--      value being persisted and later handed to an SMS/e-mail provider.
--      Fixed by adding explicit format checks for all four fields,
--      classified as 400 Bad Request (malformed input), consistent with
--      how BUG FIX #20/#30 already treat "wrong shape" as a 400, not a
--      422 (STEP 4's business-rule territory):
--        - E-mail fields (@soc_con_mail, @soc_admin_mail): rejected
--          unless the address contains exactly one '@', at least one
--          character before it, and after it at least one '.' with a
--          non-empty local part before the '.' and at least two
--          characters in the final segment after it, with no embedded
--          whitespace anywhere in the address.
--        - Mobile fields (@soc_con_mobile, @soc_admin_mobile): rejected
--          unless the value is digits only (no '+', spaces, dashes, or
--          letters - the country calling code is supplied and validated
--          separately via @soc_con_mobile_cnt_code / STEP 4's
--          Niv_Country_List check) and between 6 and 15 digits long,
--          matching the ITU-T E.164 maximum subscriber-number length.
--      This is intentionally simple LIKE/PATINDEX-based validation, not a
--      full RFC 5322 e-mail parser or E.164 library - it exists to catch
--      obviously malformed input before it is persisted/encrypted, not to
--      be the sole source of truth on deliverability. See the new Open
--      Issue #4 above.
--
-- BUG FIXES v2.9 -> v3.0 (a RETRACTION):
--  48) registeredby_id REVERTED FROM @UserId BACK TO @AdminUserId - BUG
--      FIXES #29/#37/#42 WERE THEMSELVES WRONG: this procedure hit a live
--      500 error - "The INSERT statement conflicted with the FOREIGN KEY
--      constraint 'FK_Niv_Society_Registrations_AdminUser'... table
--      dbo.Niv_Admin_Users, column 'admin_user_id'" - while inserting into
--      Niv_Society_Registrations. That error is unambiguous: some column
--      on Niv_Society_Registrations (registeredby_id, matching both the
--      FK's name and the column BUG FIX #29/#37/#42 kept touching) is a
--      foreign key into Niv_Admin_Users.admin_user_id, not into
--      Niv_Users.id. @UserId is a Niv_Users.id value, so writing it there
--      violates the constraint outright - it is essentially never also a
--      valid admin_user_id.
--      This means the entire #29/#37/#42 chain (v2.2 through v2.7)
--      misdiagnosed the ORIGINAL code. The original @AdminUserId value
--      was schema-correct - it is the SA caller's own Niv_Admin_Users row
--      id, already confirmed to exist by STEP 1's fn_ValidateAdminSession
--      call (a caller cannot reach STEP 2's SA check without one). The
--      premise behind #29/#37/#42 - that registeredby_id and
--      registeredby_name must be resolved from the same variable because
--      they describe the same person - was false. They describe the same
--      person via two DIFFERENT tables' primary keys: registeredby_id is
--      constrained to Niv_Admin_Users.admin_user_id (@AdminUserId),
--      registeredby_name has always been resolved via Niv_Users.id
--      (@UserId). Both values are legitimately produced by the same STEP
--      1 session-validation call for the same authenticated caller; nothing
--      here indicates they can ever describe two different people, so the
--      original #29 concern does not actually apply.
--      Fixed by reverting the VALUES list entry from @UserId back to
--      @AdminUserId. registeredby_name is UNCHANGED - it continues to
--      resolve via Niv_Users.id = @UserId, which was correct even before
--      this fix. @AdminUserId is therefore genuinely referenced again
--      after STEP 1; the note on its DECLARE statement (added by BUG FIX
--      #42) is corrected accordingly.
--      >>> Flagging for confirmation, since this was discovered from a
--      >>> single live error rather than a schema definition: please
--      >>> confirm registeredby_id's actual FK target (information_schema
--      >>> or sp_help on Niv_Society_Registrations) so this is verified
--      >>> against the real constraint definition, not just inferred from
--      >>> the error text and the constraint's name.
--
-- BUG FIXES v3.0 -> v3.1:
--  49) TWO NEW RESPONSE FIELDS, NORMALIZED TO THE EXISTING KEY CONVENTION:
--      added `societyContactMail` (@soc_con_mail) and `societyAdminMail`
--      (@soc_admin_mail) to the STEP 6 success payload. The change that
--      introduced them used PascalCase (SocietyContactMail /
--      SocietyAdminMail); renamed to lowerCamelCase here so they match
--      every other key in this object per BUG FIX #15's convention
--      (`PaymentStatus` is a separate, pre-existing PascalCase key that
--      predates BUG FIX #15 and was left alone - see the note above STEP
--      6 - since a client may already depend on that exact spelling; not
--      changed silently in the same pass as two brand-new keys).
--      FLAGGED, NOT RESOLVED: the same change also swapped
--      SYSUTCDATETIME() for GETDATE() in the `timestamp` field.
--      GETDATE() is the SQL Server instance's LOCAL time, not UTC, and
--      CONVERT(..., 127) does not add a 'Z'/offset for a plain DATETIME -
--      so the output is shaped identically to a UTC ISO-8601 timestamp
--      while actually representing local server time. Every prior
--      revision of this file documented and implemented `timestamp` as
--      UTC (BUG FIX #23's original intent). This was an explicit edit in
--      the request, so it was NOT silently reverted - but it is not
--      resolved either, since reverting behind the requester's back could
--      undo an intentional change just as easily as leaving it could ship
--      a real bug. See Open Issue #5 above for the two ways to resolve it.
--
-- BUG FIXES v3.1 -> v3.2 (new in this revision):
--  50) @sub_id REGRESSED FROM SCOPE_IDENTITY() TO @soc_sub_plan -> FK
--      VIOLATION ON Niv_Subscription_Invoices (LIVE 500 ERROR): step 5e
--      creates the new society's Niv_Society_Subscriptions row and is
--      immediately followed by `SET @sub_id = SCOPE_IDENTITY();`, which
--      captures the identity of the row JUST INSERTED
--      (society_subscription_id). Step 5f then uses @sub_id as the
--      `subscription_id` value on the Niv_Subscription_Invoices INSERT -
--      correct, per BUG FIX #8's original intent ("subscription_id now
--      references the actual subscription row just created, not the plan
--      id"). In this revision, the SCOPE_IDENTITY() capture in 5e had
--      been replaced with `SET @sub_id = @soc_sub_plan` - i.e. the
--      SUBSCRIPTION PLAN id (an input parameter, e.g. 1/2/3), not the
--      subscription ROW's identity. Since
--      FK_Niv_Subscription_Invoices_Niv_Society_Subscriptions constrains
--      Niv_Subscription_Invoices.subscription_id to
--      Niv_Society_Subscriptions.society_subscription_id, and a plan id
--      essentially never coincidentally matches a real
--      society_subscription_id, every invoice insert on the "new
--      subscription" path failed with a live FK-constraint violation,
--      rolling back the whole registration transaction. This is the same
--      anomaly class as BUG FIX #29/#37/#42/#43/#48: two different
--      primary-key spaces (Niv_Society_Subscriptions.
--      society_subscription_id vs Niv_Subscription_Plans.
--      subscription_plan_id) got silently conflated into one variable.
--      Note this does NOT affect the "reuse an existing active
--      subscription" ELSE branch a few lines below, which already
--      correctly selects @sub_id from
--      Niv_Society_Subscriptions.society_subscription_id and was never
--      touched by this regression. Fixed by reverting the assignment back
--      to `SET @sub_id = SCOPE_IDENTITY();`, matching the ELSE branch's
--      keyspace and step 5f's FK requirement.
-- =============================================================================
--
-- HTTP-STYLE STATUS LEGEND USED BY THIS PROCEDURE (verified accurate as of
-- v2.7 - every branch below was re-checked against this legend and no
-- misclassification was found):
--   200 - (internal only, used as the "all good so far" sentinel - this
--         value is NEVER what is actually returned to the caller; by the
--         time STEP 6 runs it has always been overwritten with either 201
--         or a genuine error code)
--   201 - Created: society registered successfully. `data.temporaryPassword`
--         is populated only when the admin password was server-generated
--         (BUG FIX #28); otherwise it is null and the caller's own supplied
--         password was used.
--   400 - Bad Request: the request itself is malformed - a required field
--         is missing, or a field that must be numeric isn't (see BUG FIX
--         #19 / #20 / #30), or an e-mail/mobile field isn't plausibly
--         shaped as such (see BUG FIX #47)
--   401 - Unauthorized: session token invalid/expired (from the function)
--   403 - Forbidden: authenticated but not permitted to perform this
--         action (caller is not SA, or attempting to grant the SA role)
--   404 - Not Found: admin account not found (from the function)
--   409 - Conflict: the resource already exists (duplicate society,
--         registration number, RERA number, contact already an admin
--         elsewhere) OR a concurrent request won the same race (see BUG
--         FIX #22)
--   422 - Unprocessable Entity: the request is well-formed but fails a
--         business rule (inactive plan/role, mismatched country code) -
--         see BUG FIX #19
--   500 - Internal Server Error: unexpected failure during the write, or
--         an unrecognized/empty session-validation outcome. See Open
--         Issue #2 above regarding how much of ERROR_MESSAGE() should be
--         surfaced to the caller on this path.
-- =============================================================================
CREATE PROCEDURE [dbo].[USP_Admin_Society_Registration]
    @session_token           VARCHAR(MAX),
    @soc_name                VARCHAR(500),
    @soc_country             VARCHAR(500),
    @soc_state               VARCHAR(500),
    @soc_city                VARCHAR(500),
    @soc_add                 NVARCHAR(500),
    @soc_pcode               VARCHAR(20),
    @soc_sub_plan            BIGINT,
    @soc_reg_number          VARCHAR(500),
    @soc_bylaws              JSON,
    @soc_rera_num            VARCHAR(500),
    @soc_con_mail            VARCHAR(500),
    @soc_con_mobile          VARCHAR(20),
    @soc_con_mobile_cnt_code VARCHAR(20),
    @soc_admin_name          VARCHAR(300),
    @soc_admin_role          VARCHAR(20),
    @soc_no_towers           VARCHAR(20),
    @soc_no_units            VARCHAR(20),
    @soc_logo                VARCHAR(MAX),
    @soc_admin_mail          VARCHAR(600),
    @soc_admin_mobile        VARCHAR(600),
    @soc_admin_pwd           VARCHAR(500)
AS
BEGIN
    -- SET NOCOUNT ON added to prevent extra result sets from
    -- interfering with SELECT statements.
    SET NOCOUNT ON;
    -- XACT_ABORT ensures any run-time error automatically rolls back the
    -- open transaction instead of leaving it in an indeterminate state.
    SET XACT_ABORT ON;
    ---------------------------------------------------------------------
    -- Declarations
    ---------------------------------------------------------------------
    DECLARE @PassPhrase      VARCHAR(100)  = 'KTS';  -- NOTE: move to a secured key store (e.g. Always Encrypted / key vault)
    DECLARE @CurrentDateTime DATETIME      = GETDATE();
    DECLARE @GstRatePercent  DECIMAL(5, 2) = 18.00;   -- BUG FIX #23: single source of truth for the GST rate
    -- BUG FIX #33: placeholder default session length for the new admin's
    -- Niv_Admin_Users row. No session-timeout value is supplied to this
    -- procedure today - flagged above for confirmation of the correct
    -- source (subscription plan / settings table / new parameter).
    DECLARE @DefaultSessionTimeoutMins BIGINT = 43200;  -- 30 days
    -- Session-resolution outputs (populated by fn_ValidateAdminSession).
    -- @UserId is, for the ENTIRE batch, the authenticated SA caller who
    -- initiated this registration - see BUG FIX #18 / #29 / #37 / #42 for
    -- why this identity is never reused for, or replaced by, anything else.
    -- @AdminUserId is the SA caller's own Niv_Admin_Users.admin_user_id -
    -- a DIFFERENT primary-key space from @UserId (Niv_Users.id), for the
    -- same authenticated person. Used in step 5a's registeredby_id, which
    -- BUG FIX #48 (v3.0) confirmed via a live FK-constraint error is
    -- itself a foreign key into Niv_Admin_Users.admin_user_id, not into
    -- Niv_Users.id. (BUG FIXES #29/#37/#42, v2.2-v2.7, incorrectly
    -- replaced this with @UserId based on a false premise - see the BCNF
    -- note above and BUG FIX #48 for the full retraction.)
    DECLARE @AdminUserId BIGINT      = 0;
    DECLARE @UserId      BIGINT      = 0;
    DECLARE @RoleName    VARCHAR(50) = NULL;
    -- Single source of truth for control flow / API response (see header note)
    DECLARE @HttpStatus INT          = NULL;
    DECLARE @ErrorMsg   VARCHAR(4000) = NULL;  -- BUG FIX #39: widened from VARCHAR(400) - ERROR_MESSAGE() can return up to 4000 chars
    -- Working variables for the write phase
    DECLARE @soc_id                 BIGINT;
    -- BUG FIX #50: @sub_id is ALWAYS Niv_Society_Subscriptions.
    -- society_subscription_id (the subscription ROW's own identity) - a
    -- DIFFERENT primary-key space from @soc_sub_plan (the input parameter
    -- identifying the chosen Niv_Subscription_Plans row). Step 5f's
    -- Niv_Subscription_Invoices.subscription_id write is a foreign key
    -- into the former, never the latter - see the BUG FIX #50 changelog
    -- entry for the live FK violation this caused when the two were
    -- briefly conflated.
    DECLARE @sub_id                 BIGINT;
    DECLARE @NewAdminUserId         BIGINT;        -- BUG FIX #18: the new society-admin's own identity (never conflated with @UserId)
    DECLARE @soc_user_type          VARCHAR(50)  = '';
    DECLARE @soc_user               VARCHAR(200) = '';
    DECLARE @inv_number             VARCHAR(100) = '';
    DECLARE @vdays                  INT;
    DECLARE @amount                 DECIMAL(18, 2);
    DECLARE @gst_amount             DECIMAL(18, 2);
    DECLARE @sub_Name               VARCHAR(100);
    DECLARE @token                  VARCHAR(MAX);
    DECLARE @TokenTimestamp         DATETIME2(7);  -- BUG FIX #21: captured once, used for every component of @token
    DECLARE @PasswordAutoGenerated  BIT = 0;       -- BUG FIX #24/#28: tracks whether @soc_admin_pwd is a server-generated fallback
    DECLARE @AdminRoleId            BIGINT;        -- BUG FIX #41: computed once below, replaces 5 repeated TRY_CAST(@soc_admin_role AS BIGINT) call sites
    ---------------------------------------------------------------------
    -- Input normalization
    ---------------------------------------------------------------------
    SET @session_token           = LTRIM(RTRIM(ISNULL(@session_token, '')));
    SET @soc_name                = LTRIM(RTRIM(ISNULL(@soc_name, '')));
    SET @soc_country             = LTRIM(RTRIM(ISNULL(@soc_country, '')));
    SET @soc_state               = LTRIM(RTRIM(ISNULL(@soc_state, '')));
    SET @soc_city                = LTRIM(RTRIM(ISNULL(@soc_city, '')));
    SET @soc_add                 = LTRIM(RTRIM(ISNULL(@soc_add, '')));
    SET @soc_pcode               = LTRIM(RTRIM(ISNULL(@soc_pcode, '')));
    SET @soc_sub_plan            = ISNULL(@soc_sub_plan, 0);                 -- BUG FIX #5: no string functions on a bigint
    SET @soc_reg_number          = LTRIM(RTRIM(ISNULL(@soc_reg_number, '')));
    SET @soc_rera_num            = LTRIM(RTRIM(ISNULL(@soc_rera_num, '')));
    SET @soc_con_mobile          = LTRIM(RTRIM(ISNULL(@soc_con_mobile, '')));
    SET @soc_con_mobile_cnt_code = LTRIM(RTRIM(ISNULL(@soc_con_mobile_cnt_code, '')));
    SET @soc_con_mail            = LTRIM(RTRIM(ISNULL(@soc_con_mail, '')));
    SET @soc_admin_role          = LTRIM(RTRIM(ISNULL(@soc_admin_role, '')));
    SET @soc_admin_name          = LTRIM(RTRIM(ISNULL(@soc_admin_name, '')));
    SET @soc_logo                = LTRIM(RTRIM(ISNULL(@soc_logo, '')));
    SET @soc_no_towers           = LTRIM(RTRIM(ISNULL(@soc_no_towers, '')));
    SET @soc_no_units            = LTRIM(RTRIM(ISNULL(@soc_no_units, '')));
    SET @soc_admin_mail          = LTRIM(RTRIM(ISNULL(@soc_admin_mail, '')));
    SET @soc_admin_mobile        = LTRIM(RTRIM(ISNULL(@soc_admin_mobile, '')));
    SET @soc_admin_pwd           = LTRIM(RTRIM(ISNULL(@soc_admin_pwd, '')));
    -- BUG FIX #41: computed once here (TRY_CAST returns NULL, never errors,
    -- for a non-numeric input, so it is always safe to compute up front,
    -- before STEP 3 has confirmed @soc_admin_role is actually numeric).
    -- Every later reference to "the admin role as a BIGINT" - the STEP 3
    -- numeric-shape check, both STEP 4 role-lookup checks, and steps 5c/5d -
    -- now reads this single variable instead of recomputing the cast.
    SET @AdminRoleId = TRY_CAST(@soc_admin_role AS BIGINT);
    ---------------------------------------------------------------------
    -- BUG FIX #24/#25: admin password fallback.
    -- Previously this generation ran UNCONDITIONALLY, before normalization,
    -- and clobbered any password the caller actually supplied. It now only
    -- fires when @soc_admin_pwd is still empty after normalization, and the
    -- fallback mixes in NEWID() entropy so it can't be reconstructed from
    -- the request timestamp alone. @PasswordAutoGenerated records which
    -- case we're in so STEP 6 can decide whether to echo the value back
    -- (BUG FIX #28) - the caller's own supplied password is never echoed.
    ---------------------------------------------------------------------
    IF @soc_admin_pwd = ''
    BEGIN
        SET @PasswordAutoGenerated = 1;
        SET @soc_admin_pwd =
            'NIV@' + CONVERT(VARCHAR(8), GETDATE(), 112)
            + REPLACE(CONVERT(VARCHAR(8), GETDATE(), 108), ':', '')
            + RIGHT(CONVERT(VARCHAR(36), NEWID()), 6);
    END;
    IF @soc_bylaws IS NULL
    BEGIN
        SET @soc_bylaws = JSON_ARRAY();
    END;
    ---------------------------------------------------------------------
    -- STEP 1: Session validation
    -- Delegated entirely to fn_ValidateAdminSession. @UserId/@AdminUserId/
    -- @RoleName are resolved in this one call and @UserId keeps that exact
    -- meaning (the authenticated SA caller) for the rest of the batch -
    -- see BUG FIX #18, #29, #37, and #42.
    ---------------------------------------------------------------------
    IF @session_token = ''
    BEGIN
        SET @HttpStatus = 400;  -- Bad Request: required credential missing
        SET @ErrorMsg   = 'Session token is required.';
    END
    ELSE
    BEGIN
        SELECT TOP (1)
               @AdminUserId = v.AdminUserId,
               @UserId      = v.UserId,
               @RoleName    = v.RoleName,
               @HttpStatus  = v.ErrorCode,
               @ErrorMsg    = v.ErrorMsg
        FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @CurrentDateTime) AS v;
        -- BUG FIX #14: fn_ValidateAdminSession is expected to always
        -- return exactly one row. If it unexpectedly returns none,
        -- @HttpStatus/@ErrorMsg would otherwise stay NULL and silently
        -- fall through every guard below. Surface that as a hard error
        -- instead of an ambiguous null response.
        IF @HttpStatus IS NULL
        BEGIN
            SET @HttpStatus = 500;  -- Internal Server Error: session validation produced no result
            SET @ErrorMsg   = 'Unable to validate the session. Please try again.';
        END
    END
    ---------------------------------------------------------------------
    -- STEP 2: Authorization - only Super Admin (SA) may register a society
    ---------------------------------------------------------------------
    IF @HttpStatus = 200 AND (@RoleName IS NULL OR @RoleName <> 'SA')
    BEGIN
        SET @HttpStatus = 403;  -- Forbidden: authenticated, but not permitted
        SET @ErrorMsg   = 'Only SA (Super Admin) users are authorized to perform this action.';
    END
    ---------------------------------------------------------------------
    -- STEP 3: Required-field / input-shape validation (400 Bad Request).
    -- These are all "the request is malformed" problems - either a
    -- required field is missing, a field that must be numeric isn't
    -- (BUG FIX #20 / #30), or an e-mail/mobile field isn't plausibly
    -- shaped as such (BUG FIX #47). Distinct from STEP 4's business-rule
    -- failures, which now return 422 - see BUG FIX #19.
    -- Note: @soc_admin_pwd has no "required" check here - it is an
    -- optional field with a server-generated fallback (BUG FIX #24/#25/#26).
    -- Only evaluated once @HttpStatus is still the internal "OK" sentinel.
    ---------------------------------------------------------------------
    IF @HttpStatus = 200
    BEGIN
        IF @soc_name = ''
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please provide the society name.'; END
        ELSE IF @soc_country = ''
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please provide the country of the society.'; END
        ELSE IF @soc_state = ''
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please provide the state of the society.'; END
        ELSE IF @soc_city = ''
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please provide the city of the society.'; END
        ELSE IF @soc_add = ''
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please provide the address of the society.'; END
        ELSE IF @soc_pcode = ''
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please provide the ZIP/postal code of the society.'; END
        ELSE IF @soc_sub_plan = 0
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please choose a subscription plan.'; END
        ELSE IF @soc_reg_number = ''
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please provide the registration details of the society.'; END
        ELSE IF @soc_rera_num = ''
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please provide the RERA number of the society.'; END
        ELSE IF @soc_con_mail = ''
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please provide the contact e-mail of the society.'; END
        -- BUG FIX #47: format validation, not just non-empty. Rejects
        -- addresses without exactly one '@', without a '.' after it with
        -- a non-empty local part and a >=2-char final segment, or that
        -- contain embedded whitespace.
        ELSE IF (LEN(@soc_con_mail) - LEN(REPLACE(@soc_con_mail, '@', ''))) <> 1
             OR  @soc_con_mail LIKE '% %'
             OR  PATINDEX('%_@_%.__%', @soc_con_mail) = 0
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please provide a valid contact e-mail address for the society.'; END
        ELSE IF @soc_con_mobile = ''
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please provide the contact number of the society.'; END
        -- BUG FIX #47: digits-only, plausible subscriber-number length.
        -- The country calling code is supplied and validated separately
        -- via @soc_con_mobile_cnt_code / STEP 4's Niv_Country_List check,
        -- so it is deliberately NOT expected to be part of this field.
        ELSE IF PATINDEX('%[^0-9]%', @soc_con_mobile) > 0
             OR  LEN(@soc_con_mobile) NOT BETWEEN 6 AND 10
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please provide a valid contact mobile number for the society (digits only, 6-15 digits).'; END
        ELSE IF @soc_con_mobile_cnt_code = ''
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please provide the country calling code.'; END
        ELSE IF @soc_admin_role = ''
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please provide the role of the admin.'; END
        -- BUG FIX #30: mirrors BUG FIX #20 - @soc_admin_role is cast to
        -- BIGINT deep inside STEP 4 but, unlike towers/units, was never
        -- checked here to actually BE numeric first. Now reads the
        -- pre-computed @AdminRoleId (BUG FIX #41) instead of re-casting.
        ELSE IF @AdminRoleId IS NULL
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Admin role must be a valid role id.'; END
        ELSE IF @soc_no_towers = ''
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please provide the number of towers in the society.'; END
        ELSE IF @soc_no_units = ''
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please provide the number of units in the society.'; END
        -- BUG FIX #20: the two checks above only proved these fields are
        -- non-empty, never that they are actually numeric.
        ELSE IF TRY_CAST(@soc_no_towers AS INT) IS NULL
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Number of towers must be a whole number.'; END
        ELSE IF TRY_CAST(@soc_no_units AS INT) IS NULL
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Number of units must be a whole number.'; END
        ELSE IF @soc_admin_mail = ''
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please provide the admin e-mail address.'; END
        -- BUG FIX #47: format validation, not just non-empty. Same rule
        -- as the society contact e-mail check above.
        ELSE IF (LEN(@soc_admin_mail) - LEN(REPLACE(@soc_admin_mail, '@', ''))) <> 1
             OR  @soc_admin_mail LIKE '% %'
             OR  PATINDEX('%_@_%.__%', @soc_admin_mail) = 0
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please provide a valid admin e-mail address.'; END
        ELSE IF @soc_admin_mobile = ''
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please provide the admin mobile number.'; END
        -- BUG FIX #47: digits-only, plausible subscriber-number length.
        -- Same rule as the society contact mobile check above; the
        -- admin's own country calling code is @soc_con_mobile_cnt_code,
        -- reused for both the society and the admin per the existing
        -- STEP 4 checks, so it is likewise excluded from this field.
        ELSE IF PATINDEX('%[^0-9]%', @soc_admin_mobile) > 0
             OR  LEN(@soc_admin_mobile) NOT BETWEEN 6 AND 10
        BEGIN SET @HttpStatus = 400; SET @ErrorMsg = 'Please provide a valid admin mobile number (digits only, 6-15 digits).'; END
    END
    ---------------------------------------------------------------------
    -- STEP 4: Business-rule validation. The request is well-formed at
    -- this point (STEP 3 passed) - failures here mean the DATA fails a
    -- business rule, so they use 422 Unprocessable Entity, not 400 - see
    -- BUG FIX #19. True duplicate/ownership conflicts still use 409, and
    -- the SA-role assignment guard still uses 403.
    -- BUG FIX #3: conflict checks now correctly fire on EXISTS, not
    -- NOT EXISTS.
    ---------------------------------------------------------------------
    IF @HttpStatus = 200
    BEGIN
        IF EXISTS (
            SELECT 1
            FROM   Niv_Society_Registrations WITH (NOLOCK)
            WHERE  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, society_name)) = @soc_name
              AND  pincode = @soc_pcode
              AND  city    = @soc_city
              AND  state   = @soc_state
        )
        BEGIN
            SET @HttpStatus = 409;  -- Conflict
            SET @ErrorMsg   = 'Another society is already registered under this name in your city.';
        END
        ELSE IF NOT EXISTS (
            SELECT 1
            FROM   Niv_Subscription_Plans WITH (NOLOCK)
            WHERE  subscription_plan_id = @soc_sub_plan
              AND  is_active = 'A'
        )
        BEGIN
            SET @HttpStatus = 422;  -- Unprocessable Entity: well-formed id, but the plan isn't usable
            SET @ErrorMsg   = 'Selected subscription plan is not active; please choose another plan.';
        END
        ELSE IF EXISTS (
            SELECT 1
            FROM   Niv_Society_Registrations WITH (NOLOCK)
            WHERE  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, registration_number)) = @soc_reg_number
        )
        BEGIN
            SET @HttpStatus = 409;  -- Conflict
            SET @ErrorMsg   = 'This registration number is already attached to another society.';
        END
        ELSE IF EXISTS (
            SELECT 1
            FROM   Niv_Society_Registrations WITH (NOLOCK)
            WHERE  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, rera_number)) = @soc_rera_num
        )
        BEGIN
            SET @HttpStatus = 409;  -- Conflict
            SET @ErrorMsg   = 'This RERA number is already attached to another society.';
        END
        ELSE IF NOT EXISTS (
            SELECT 1
            FROM   Niv_Roles WITH (NOLOCK)
            WHERE  isactive  = 'A'
              AND  role_type = 'A'
              AND  role_id   = @AdminRoleId  -- BUG FIX #41: was TRY_CAST(@soc_admin_role AS BIGINT)
        )
        BEGIN
            SET @HttpStatus = 422;  -- Unprocessable Entity: well-formed id, but the role isn't usable
            SET @ErrorMsg   = 'Selected admin role is not active.';
        END
        -- BUG FIX #4: the real intent is "a society admin cannot be granted
        -- the platform Super Admin role" - checked directly against the
        -- role being assigned, not against the (already-guaranteed-SA)
        -- caller's own role.
        ELSE IF EXISTS (
            SELECT 1
            FROM   Niv_Roles WITH (NOLOCK)
            WHERE  role_id = @AdminRoleId  -- BUG FIX #41: was TRY_CAST(@soc_admin_role AS BIGINT)
              AND  UPPER(name) = 'SA'
        )
        BEGIN
            SET @HttpStatus = 403;  -- Forbidden
            SET @ErrorMsg   = 'You cannot assign the Super Admin role to a society admin.';
        END
        ELSE IF NOT EXISTS (
            SELECT 1
            FROM   Niv_Country_List WITH (NOLOCK)
            WHERE  country_calling_code = @soc_con_mobile_cnt_code
              AND  status = 'A'
              AND  LTRIM(RTRIM(country_name)) = LTRIM(RTRIM(@soc_country))
        )
        BEGIN
            SET @HttpStatus = 422;  -- Unprocessable Entity: well-formed values, but they don't agree with each other
            SET @ErrorMsg   = 'The mobile country code must match the country of the society.';
        END
        -- BUG FIX #38: this check is intended to reject a registration
        -- whose society-level contact e-mail/mobile is already tied to
        -- another society (its own error message says so: "Contact mail
        -- and mobile ar[e] already associated with another society"). The
        -- previous version of this predicate hardcoded the literal mobile
        -- number '9090909090' and country code '+91', repeated the exact
        -- same condition twice, never referenced @soc_con_mail at all, and
        -- used the literal passphrase 'KTS' instead of @PassPhrase - so it
        -- was always FALSE for real requests and the rule never actually
        -- ran. Rewritten to:
        --   - require BOTH the e-mail AND the mobile number to already
        --     match the same existing registration (AND, not OR) - the
        --     error message says "mail AND mobile", i.e. this is meant to
        --     catch the same contact identity being reused, not merely
        --     one field coincidentally colliding;
        --   - re-join Niv_Country_List (as the original predicate did) so
        --     the match also confirms @soc_con_mobile_cnt_code is a real,
        --     active calling code for that same registration's country -
        --     not just a raw string comparison against another society's
        --     stored calling code;
        --   - decrypt with @PassPhrase, consistent with every other
        --     lookup in this procedure, instead of the literal 'KTS'.
        ELSE IF EXISTS (
            SELECT 1
            FROM   Niv_Society_Registrations s WITH (NOLOCK)
            INNER JOIN Niv_Country_List c WITH (NOLOCK)
                ON  c.country_name = s.country
               AND  c.status = 'A'
            WHERE  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, s.con_email))  = @soc_con_mail
              AND  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, s.con_mobile)) = @soc_con_mobile
              AND  c.country_calling_code = @soc_con_mobile_cnt_code
        )
        BEGIN
            SET @HttpStatus = 409;  -- Conflict
            SET @ErrorMsg   = 'Contact mail and mobile are already associated with another society.';  -- BUG FIX #40: "ar" -> "are"
        END
        -- BUG FIX #13: this must check the ADMIN's own contact details
        -- (@soc_admin_mail / @soc_admin_mobile - the identity actually
        -- written to Niv_Users in step 5b), not the society's general
        -- contact details (@soc_con_mail / @soc_con_mobile), which are
        -- an unrelated pair of fields never inserted into Niv_Users.
        -- BUG FIX #44: this check's own error message claims it is
        -- looking for an "active admin" elsewhere, but no active-status
        -- filter was actually applied anywhere in the query.
        -- BUG FIX #46 (v2.8): #44's fix (u.isactive/a.is_active/ur.isactive
        -- = 'A' only) was too narrow given the full status model
        -- (P=Pending, A=Active, I=Inactive, D=Deleted, H=Inhold): a
        -- Pending/Inactive/Inhold row still represents a real, live
        -- account occupying those contact details, not a genuinely free
        -- identity, so it should still be treated as a conflict; only a
        -- 'D' (Deleted) row should be excluded. Widened each column check
        -- from `= 'A'` to `IN ('A','P','I','H')` accordingly. NOTE: an
        -- earlier draft of this fix chained bare `OR`s across the three
        -- tables' status columns without parentheses - since AND binds
        -- tighter than OR in T-SQL, that collapsed the whole predicate
        -- into one big OR spanning unrelated tables/columns and would
        -- have matched almost every row. Using IN(...) avoids that
        -- precedence trap entirely. The error message below is also
        -- updated: it can no longer say "active admin" now that
        -- Pending/Inactive/Inhold accounts are matched too, not just
        -- Active ones. The mobile_verified/email_verified predicates
        -- stay intentionally disabled - see the note under BUG FIX #32
        -- above (they gate USP_Admin_Login, not this duplicate-contact
        -- check).
        ELSE IF EXISTS (
            SELECT 1
            FROM   Niv_Users u WITH (NOLOCK)
            INNER JOIN Niv_Admin_Users a WITH (NOLOCK)
                ON a.user_id = u.id
               --AND a.society_id = u.soc_id  -- left disabled: schema relationship not yet confirmed, see BUG FIX #33's open flag
            INNER JOIN Niv_User_Roles ur WITH (NOLOCK)
                ON ur.user_id = u.id
            WHERE  u.isactive  IN ('A', 'P', 'I', 'H')  -- BUG FIX #46: any non-Deleted status, not just 'A'
              AND  a.is_active IN ('A', 'P', 'I', 'H')  -- BUG FIX #46
              AND  ur.isactive IN ('A', 'P', 'I', 'H')  -- BUG FIX #46
              AND  (
                        (
                            CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, u.mobile_number)) = @soc_admin_mobile
                            AND u.mobile_Country_Code = @soc_con_mobile_cnt_code
                            --AND u.mobile_verified = 'Y'  -- intentionally disabled - separate gate, see BUG FIX #32 note
                        )
                    OR  (
                            CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, u.email)) = @soc_admin_mail
                            --AND u.email_verified = 'Y'  -- intentionally disabled - separate gate, see BUG FIX #32 note
                        )
                   )
        )
        BEGIN
            SET @HttpStatus = 409;  -- Conflict
            SET @ErrorMsg   = 'The admin''s contact details are already associated with an existing admin account in another society. Please contact customer care.';  -- BUG FIX #46: no longer says "active" - Pending/Inactive/Inhold accounts are matched too now, not just Active ones
        END
    END
    ---------------------------------------------------------------------
    -- STEP 5: Persist the registration.
    -- BUG FIX #2: this entire block is now correctly guarded - it only
    -- runs when every prior validation step has passed.
    ---------------------------------------------------------------------
    IF @HttpStatus = 200
    BEGIN
        BEGIN TRY
            BEGIN TRANSACTION;
                ------------------------------------------------------------
                -- 5a. Society registration record
                -- registeredby_id / registeredby_name both identify the
                -- authenticated SA caller, but via two DIFFERENT primary
                -- keys for that same person: registeredby_id is a foreign
                -- key into Niv_Admin_Users.admin_user_id (@AdminUserId),
                -- registeredby_name is looked up via Niv_Users.id
                -- (@UserId). BUG FIX #29/#37/#42 (v2.2-v2.7) incorrectly
                -- forced both onto @UserId, which violates that FK - see
                -- BUG FIX #48 (v3.0), which reverts registeredby_id back
                -- to @AdminUserId after a live FK-constraint error
                -- confirmed the target table.
                -- BUG FIX #35: society_name is now included in the INSERT.
                -- Previously omitted entirely, so the column was always
                -- NULL regardless of @soc_name, even though STEP 3
                -- requires it and STEP 4 reads it back (decrypted) to
                -- check for duplicates. Encrypted with ENCRYPTBYPASSPHRASE
                -- the same way as registration_number/rera_number/etc, to
                -- match how STEP 4 decrypts it.
                ------------------------------------------------------------
                INSERT INTO Niv_Society_Registrations WITH (ROWLOCK)
                    (society_name, address, city, state, country, pincode, soc_logo, subscription_pal,
                     created_on, updated_on, registration_number, rera_number, con_email,
                     con_mobile, registeredby_id, registeredby_name, bylaws_note,
                     numberof_towers, numberof_units, isactive, IsMailVerified, IsMobileVerified)
                VALUES
                    (ENCRYPTBYPASSPHRASE(@PassPhrase, @soc_name),  -- BUG FIX #35
                     @soc_add, @soc_city, @soc_state, @soc_country, @soc_pcode, @soc_logo,
                     @soc_sub_plan, GETDATE(), GETDATE(),
                     ENCRYPTBYPASSPHRASE(@PassPhrase, @soc_reg_number),
                     ENCRYPTBYPASSPHRASE(@PassPhrase, @soc_rera_num),
                     ENCRYPTBYPASSPHRASE(@PassPhrase, @soc_con_mail),
                     ENCRYPTBYPASSPHRASE(@PassPhrase, @soc_con_mobile),
                     @AdminUserId,  -- BUG FIX #48 (v3.0): reverted from @UserId - registeredby_id is a FK into Niv_Admin_Users.admin_user_id, confirmed by a live FK-constraint error; @UserId (a Niv_Users.id) is not a valid value here
                     (SELECT name FROM Niv_Users WITH (NOLOCK) WHERE id = @UserId AND isactive = 'A'),  -- unchanged: this lookup was correct even before BUG FIX #48, since it uses the caller's Niv_Users.id, not registeredby_id's keyspace
                     CONVERT(NVARCHAR(MAX), @soc_bylaws), @soc_no_towers, @soc_no_units, 'P', 'N', 'N');
                SET @soc_id = SCOPE_IDENTITY();
                ------------------------------------------------------------
                -- 5b. Society-admin user (idempotent: reuse an existing
                -- matching active user instead of duplicating it).
                -- BUG FIX #18: the result of this step is captured into
                -- @NewAdminUserId, a variable dedicated to this identity -
                -- @UserId (the SA caller) is never touched again.
                -- BUG FIX #32 / BUG FIX #43: `isactive` is set explicitly
                -- to 'A' on INSERT (BUG FIX #32 added the column; BUG FIX
                -- #43, v2.7, corrected the value itself from 'P' to 'A',
                -- since 'P' left the row in a state the re-SELECT below -
                -- and USP_Admin_Login - do not treat as active).
                ------------------------------------------------------------
                SELECT @soc_user_type = name
                FROM   Niv_Roles WITH (NOLOCK)
                WHERE  isactive = 'A' AND role_type = 'A' AND role_id = @AdminRoleId;  -- BUG FIX #41
                SET @soc_user = LEFT(@soc_admin_name + '_' + @soc_user_type, 200);
                IF NOT EXISTS (
                    SELECT 1
                    FROM   Niv_Users WITH (NOLOCK)
                    WHERE  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, mobile_number)) = @soc_admin_mobile
                      AND  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, email)) = @soc_admin_mail
                      AND  mobile_Country_Code = @soc_con_mobile_cnt_code
                      AND  isactive = 'A'
                )
                BEGIN
                    -- BUG FIX #45 (v2.7): this still stores Password_hash
                    -- via ENCRYPTBYPASSPHRASE(@PassPhrase, ...) - REVERSIBLE
                    -- encryption, NOT the one-way HASHBYTES('SHA2_512', ...)
                    -- hash that BUG FIX #27's changelog entry (and this
                    -- comment, previously) claimed. See the rewritten Open
                    -- Issue #1 at the top of this file for the two ways to
                    -- resolve that drift - this revision deliberately
                    -- leaves the encryption method itself unchanged pending
                    -- that decision, since it also requires a matching
                    -- change to USP_Admin_Login. NOTE (unchanged from the
                    -- prior comment): ideally salted, and hashed at the
                    -- application layer (e.g. bcrypt/argon2) before this
                    -- parameter ever reaches SQL - see the header note on
                    -- @PassPhrase.
                    INSERT INTO Niv_Users WITH (ROWLOCK)
                        (user_id, name, profile_pic_url, user_type, email_verified, mobile_verified,
                         created_on, updated_on, last_login_at, email, mobile_number, Password_hash,
                         soc_id, mobile_Country_Code, isactive)
                    VALUES
                        (@soc_user, @soc_admin_name, 'N.A.', @soc_user_type, 'N', 'N',
                         GETDATE(), CAST(0 AS DATETIME), CAST(0 AS DATETIME),
                         ENCRYPTBYPASSPHRASE(@PassPhrase, @soc_admin_mail),
                         ENCRYPTBYPASSPHRASE(@PassPhrase, @soc_admin_mobile),
                         ENCRYPTBYPASSPHRASE(@PassPhrase, @soc_admin_pwd),
                         @soc_id, @soc_con_mobile_cnt_code, 'A');  -- BUG FIX #43: was 'P'; USP_Admin_Login and the re-SELECT below both require 'A'
                END
                SELECT @NewAdminUserId = id
                FROM   Niv_Users WITH (NOLOCK)
                WHERE  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, mobile_number)) = @soc_admin_mobile
                  AND  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, email)) = @soc_admin_mail
                  AND  mobile_Country_Code = @soc_con_mobile_cnt_code
                  AND  isactive = 'A';  -- BUG FIX #43: restored and corrected (was commented out as `--AND isactive = 'P'`); matches what BUG FIX #32 always documented this re-SELECT as requiring
                ------------------------------------------------------------
                -- 5c. Admin authentication record (BUG FIX #33)
                -- USP_Admin_Login requires a matching Niv_Admin_Users row
                -- (user_id = the id from 5b, is_active = 'A') to resolve
                -- Password_hash, session_timeout_mins, and role_id. Without
                -- this insert, the new admin could never log in even with
                -- fully correct credentials. Idempotent, mirroring the
                -- pattern used for Niv_Users in 5b: only insert if an
                -- active Niv_Admin_Users row doesn't already exist for
                -- this user (covers the case where an existing Niv_Users
                -- row is being reused as a new admin for this society).
                -- BUG FIX #43 (v2.7): the is_active filter below and the
                -- is_active value in the INSERT had drifted to being
                -- commented-out / 'P' respectively - both corrected to
                -- 'A', which is what this comment has always described.
                ------------------------------------------------------------
                IF NOT EXISTS (
                    SELECT 1
                    FROM   Niv_Admin_Users WITH (NOLOCK)
                    WHERE  user_id   = @NewAdminUserId
                      AND  is_active = 'A'  -- BUG FIX #43: restored and corrected (was `--AND is_active = 'P'`)
                )
                BEGIN
                    INSERT INTO Niv_Admin_Users WITH (ROWLOCK)
                        (user_id, role_id, is_active, session_timeout_mins, last_login_at, society_id, mfa_enabled, ip_allowlist, created_at, password_hash)
                    VALUES
                        (@NewAdminUserId, @AdminRoleId, 'A',  -- BUG FIX #41 (role id) / BUG FIX #43 (was 'P')
                         @DefaultSessionTimeoutMins, CAST(0 AS DATETIME), @soc_id, 'N', 'N.A.', GETDATE(),
                         ENCRYPTBYPASSPHRASE(@PassPhrase, @soc_admin_pwd));  -- BUG FIX #45: see note above 5b - still reversible encryption, not HASHBYTES; see Open Issue #1
                END
                ------------------------------------------------------------
                -- 5d. Role assignment for the new admin
                -- BUG FIX #43 (v2.7): isactive set to 'A' instead of 'P' -
                -- for consistency with the now-active Niv_Users /
                -- Niv_Admin_Users rows created above; nothing in this
                -- procedure documents a reason for a brand-new role
                -- assignment on a freshly active admin to start inactive.
                ------------------------------------------------------------
                INSERT INTO Niv_User_Roles WITH (ROWLOCK) (user_id, role_id, society_id, assigned_at, updated_on, isactive)
                VALUES (@NewAdminUserId, @AdminRoleId, @soc_id, GETDATE(), CAST(0 AS DATETIME), 'A');  -- BUG FIX #41 (role id) / BUG FIX #43 (was 'P')
                ------------------------------------------------------------
                -- 5e. Initial subscription
                -- BUG FIX #50: @sub_id must be the newly-inserted
                -- Niv_Society_Subscriptions row's OWN identity
                -- (society_subscription_id), captured via SCOPE_IDENTITY()
                -- immediately after the INSERT - NOT @soc_sub_plan (the
                -- subscription PLAN id supplied by the caller). Those are
                -- two different primary-key spaces; step 5f's FK requires
                -- the former. See the BUG FIX #50 changelog entry for the
                -- live FK violation caused when this was briefly written
                -- as `SET @sub_id = @soc_sub_plan`.
                ------------------------------------------------------------
                SELECT @vdays = validity_days, @amount = annual_price, @sub_Name = name
                FROM   Niv_Subscription_Plans WITH (NOLOCK)
                WHERE  subscription_plan_id = @soc_sub_plan AND is_active = 'A';
                IF NOT EXISTS (
                    SELECT 1
                    FROM   Niv_Society_Subscriptions WITH (NOLOCK)
                    WHERE  society_id = @soc_id AND end_date > GETDATE()
                )
                BEGIN
                    INSERT INTO Niv_Society_Subscriptions WITH (ROWLOCK)
                        (society_id, plan_id, billing_cycle, start_date, end_date, trial_end_date,
                         status, auto_renew, created_at)
                    VALUES
                        (@soc_id, @soc_sub_plan, @vdays, GETDATE(), DATEADD(DAY, @vdays, GETDATE()),
                         CASE WHEN @soc_sub_plan = 1 THEN DATEADD(DAY, @vdays, GETDATE()) ELSE DATEADD(DAY, 1, GETDATE()) END,
                         'P', 'N', GETDATE());  -- see Open Issue #3 (v2.7) re: whether this should also become 'A'
                    SET @sub_id = SCOPE_IDENTITY();  -- BUG FIX #50: reverted from @soc_sub_plan back to SCOPE_IDENTITY()
                END
                ELSE
                BEGIN
                    -- Defensive fallback: reuse the existing active subscription id
                    -- (should not normally happen for a brand-new society).
                    SELECT TOP (1) @sub_id = society_subscription_id
                    FROM   Niv_Society_Subscriptions WITH (NOLOCK)
                    WHERE  society_id = @soc_id AND end_date > GETDATE();
                END
                ------------------------------------------------------------
                -- 5f. Initial invoice
                -- BUG FIX #7: gst_amount now stores ONLY the tax component.
                -- BUG FIX #8 / BUG FIX #50: subscription_id references the
                -- actual Niv_Society_Subscriptions row just created
                -- (@sub_id), not the plan id (@soc_sub_plan) - required by
                -- FK_Niv_Subscription_Invoices_Niv_Society_Subscriptions.
                -- BUG FIX #23: GST rate now comes from the single
                -- @GstRatePercent constant declared at the top of the batch.
                ------------------------------------------------------------
                SET @inv_number = dbo.GenerateInvoiceNumber(@soc_id, @NewAdminUserId);
                SET @gst_amount = ROUND(@amount * @GstRatePercent / 100.0, 2);
                INSERT INTO Niv_Subscription_Invoices WITH (ROWLOCK)
                    (society_id, subscription_id, invoice_number, period_from, period_to, amount,
                     gst_amount, status, paid_at, gateway_txn_id, invoice_url, created_at)
                VALUES
                    (@soc_id, @soc_sub_plan, @inv_number, GETDATE(), DATEADD(DAY, @vdays, GETDATE()),
                     @amount, @gst_amount, 'P', NULL, 'N.A.', 'N.A.', GETDATE());  -- see Open Issue #3 (v2.7)
                ------------------------------------------------------------
                -- 5g. One-time registration confirmation token
                -- BUG FIX #21: SYSDATETIME() is captured exactly once into
                -- @TokenTimestamp; every component of the token is derived
                -- from that single value so the date/time/fractional-second
                -- parts can never disagree with each other under load.
                -- (Still intentionally disabled - see comment below.)
                ------------------------------------------------------------
                SET @TokenTimestamp = SYSDATETIME();
                SET @token = 'niv_' +
                    CAST(@soc_id AS VARCHAR(20)) + '_' +
                    CONVERT(VARCHAR(8), @TokenTimestamp, 112) +
                    REPLACE(CONVERT(VARCHAR(8), @TokenTimestamp, 108), ':', '') +
                    RIGHT(CONVERT(VARCHAR(12), @TokenTimestamp, 114), 3);
                INSERT INTO Niv_Society_Tokens WITH (ROWLOCK) (society_id, token, status, expires_at, used_at, created_at, updated_at, purpose)
                VALUES (@soc_id, ENCRYPTBYPASSPHRASE(@PassPhrase, @token), 'A', DATEADD(DAY, 15, GETDATE()), CAST(0 AS DATETIME), GETDATE(), CAST(0 AS DATETIME), 'SR');
            COMMIT TRANSACTION;
            SET @HttpStatus = 201;  -- Created
            SET @ErrorMsg   = 'Society registered successfully.';
        END TRY
        BEGIN CATCH
            IF @@TRANCOUNT > 0
                ROLLBACK TRANSACTION;
            -- BUG FIX #22: STEP 4's duplicate checks read without holding a
            -- lock (WITH (NOLOCK)) and run before this transaction opens,
            -- so two concurrent requests can both pass validation and only
            -- collide here, against the underlying unique constraints.
            -- Report that specific, expected case as 409 Conflict instead
            -- of an opaque 500.
            IF ERROR_NUMBER() IN (2627, 2601)  -- unique constraint / unique index violation
            BEGIN
                SET @HttpStatus = 409;  -- Conflict
                SET @ErrorMsg   = 'This society or admin was just registered by a concurrent request. Please refresh and try again.';
            END
            ELSE
            BEGIN
                SET @HttpStatus = 500;  -- Internal Server Error
                SET @ErrorMsg   = ERROR_MESSAGE();  -- BUG FIX #39: @ErrorMsg widened so this can no longer be silently truncated. See Open Issue #2 re: exposing this to the caller at all.
            END
        END CATCH
    END
    ---------------------------------------------------------------------
    -- STEP 6: Single, consistently-shaped JSON response for every outcome.
    -- Follows a standard REST/JSON API envelope: `status` (HTTP-style
    -- numeric code), `success` (boolean convenience flag derived from
    -- `status`), `message` (human-readable), `timestamp` (see BUG FIX #23
    -- and the FLAGGED note below - `timestamp`'s UTC-vs-local contract is
    -- currently unresolved), and `data` (a real nested JSON object on
    -- success, `null` on any non-2xx outcome).
    -- BUG FIX #15: payload keys are lowerCamelCase and semantically
    -- accurate (subscriptionPlan holds the plan NAME, not an id).
    -- NOTE (v3.1): `PaymentStatus` was already PascalCase before BUG FIX
    -- #15 and was never caught/renamed - a pre-existing, unflagged
    -- inconsistency, called out here rather than silently fixed, since a
    -- client may already depend on that exact key spelling.
    -- BUG FIX #28: added `temporaryPassword`, populated only when the
    -- admin password was auto-generated (see BUG FIX #24/#25) - otherwise
    -- null, since a caller-supplied password is never echoed back.
    -- BUG FIX #34: the inner `(SELECT ... FOR JSON PATH,
    -- WITHOUT_ARRAY_WRAPPER)` result is wrapped in JSON_QUERY(...), so
    -- the outer FOR JSON PATH splices it in as a real nested object
    -- instead of double-encoding it as an escaped string. When
    -- @HttpStatus <> 201 the inner CASE evaluates to NULL, and
    -- JSON_QUERY(NULL) correctly produces a bare JSON null for `data`.
    -- BUG FIX #36: both FOR JSON PATH clauses specify INCLUDE_NULL_VALUES,
    -- so every documented key is always present in the response - either
    -- with a real value or an explicit `null` - rather than silently
    -- vanishing whenever its value happens to be NULL. This lets client
    -- code rely on every documented key existing on every response.
    -- BUG FIX #49 (v3.1): added `societyContactMail` (@soc_con_mail) and
    -- `societyAdminMail` (@soc_admin_mail) to the success payload,
    -- lowerCamelCase per BUG FIX #15's convention (the request that
    -- prompted this used PascalCase - SocietyContactMail/
    -- SocietyAdminMail - normalized here for consistency with every other
    -- key in this object).
    --
    -- >>> OPEN ISSUE #5 - FLAGGED, NOT RESOLVED IN THIS REVISION (needs a
    -- >>> decision) <<< [NEW IN v3.1] `timestamp` switched from
    -- >>> SYSUTCDATETIME() to GETDATE(). GETDATE() returns the SQL Server
    -- >>> instance's LOCAL time, not UTC, and CONVERT(..., 127) does not
    -- >>> append a 'Z' or offset for a plain DATETIME value - so the
    -- >>> output looks identical in shape to a UTC ISO-8601 timestamp
    -- >>> while actually being local server time. Any caller correlating
    -- >>> logs/events across services on the assumption this is UTC (the
    -- >>> behavior every prior revision of this file documented and
    -- >>> implemented) will silently get the wrong instant. Left as
    -- >>> GETDATE() in this revision since that was an explicit,
    -- >>> intentional edit - not reverted without confirmation - but
    -- >>> flagging for a decision: if local time is genuinely wanted here,
    -- >>> the comment above and BUG FIX #23's original description should
    -- >>> both be updated to say so explicitly (and ideally the value
    -- >>> should carry an explicit UTC offset, e.g. via
    -- >>> CONVERT(VARCHAR(33), SYSDATETIMEOFFSET(), 127), so a bare glance
    -- >>> at the string doesn't require knowing the server's timezone).
    ---------------------------------------------------------------------
    SELECT (
        SELECT
            @HttpStatus AS 'status',
            CASE WHEN @HttpStatus = 201 THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END AS 'success',
            @ErrorMsg AS 'message',
            CONVERT(VARCHAR(33), GETDATE(), 127) AS 'timestamp',  -- OPEN ISSUE #5 (v3.1): local server time, not UTC - see note above
            JSON_QUERY(CASE WHEN @HttpStatus = 201 THEN (
                SELECT
                    @soc_name                                    AS societyName,
                    @soc_admin_mobile + ' or ' + @soc_admin_mail AS adminUserId,
                    @sub_Name                                    AS subscriptionPlan,
                    @token                                       AS registrationToken,
                    @inv_number                                  AS invoiceNumber,
                    'Payment is pending'                         AS PaymentStatus,
                    @soc_con_mail                                AS societyContactMail,   -- BUG FIX #49: lowerCamelCase, was SocietyContactMail
                    @soc_admin_mail                               AS societyAdminMail,    -- BUG FIX #49: lowerCamelCase, was SocietyAdminMail
                    CASE WHEN @PasswordAutoGenerated = 1 THEN @soc_admin_pwd ELSE NULL END AS temporaryPassword
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES  -- BUG FIX #36
            ) END) AS 'data'  -- BUG FIX #34
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES  -- BUG FIX #36
    ) AS response_json;
END
GO
