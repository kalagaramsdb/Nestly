# Conventions

## Naming (as used in the current schema)
- Tables: `Niv_<Area>_<Name>`
- Stored procedures: `USP_<Area>_<Action>` (e.g. `USP_Admin_Staff_KYC_Documents_GET`)
- Functions: `FN_` / `fn_` prefix - pick one casing for new objects
- Indexes: `IX_<Table>_<Columns>`; foreign keys: `FK_<Child>_<Parent>`; checks: `CK_<Table>_<Column>`

## Script rules
- Procs, functions, views: `CREATE OR ALTER`.
- Tables / columns / indexes in migrations: guard with `IF NOT EXISTS`.
- Keep the header comment block (author, dates, description, parameters, change log).
- One object per file; file name = object name.
- Dates in change logs: `YYYY-MM-DD`.

## Security
- Grant the app login the minimum needed (`EXECUTE`, plus data read/write if required), not `db_owner`.
- No passwords or secrets in any script.
