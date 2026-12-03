# Review notes from the first export

- 8 of 11 database users are `db_owner` (individuals and the backend app users) - reduce.
- `AUTO_CLOSE ON` - normally should be `OFF`.
- `ANSI_NULLS OFF` / `QUOTED_IDENTIFIER OFF` database defaults are deprecated.
- `.mdf` / `.ldf` paths are hard-coded to one machine.
- Database is named `nivasshub_clone` - confirm whether this repo represents production.
- Mixed `FN_` / `fn_` and `USP_` / `usp_` / `NIV_` prefixes.
