<!-- area: Modules -->
- **A question of SQLite that ran before `ALTER TABLE` has the new columns after it** (#2657): `db eval` with an array, with variables, and as a list took the count and the names of the columns from before the change, so a new column was missing with no error.
