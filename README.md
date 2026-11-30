# db-dump

Dumps all databases of a locally installed MariaDB/MySQL or PostgreSQL instance, one gzip-compressed file per database. Meant to run daily from cron.

## How it works

- Lists all databases of the instance, skips the system databases and anything in `EXCLUDE_DBS`.
- Writes one plain-SQL dump per database to `<DUMP_DIR>/<database>/<database>_<YYYY-MM-DD_HHMMSS>.sql.gz`.
- Writes each dump under a temporary name, checks it with `gzip -t` and only then renames it. A broken dump never replaces a good one.
- Keeps the newest `KEEP_DUMPS` dumps per database and deletes older ones after a successful dump.
- If one database fails, the others are still dumped. The run then ends with exit code 6 and no marker file.
- Dump files are readable by root only (`600`, directories `700`).
- No database password is needed: the script logs in as root via the unix socket (MariaDB/MySQL) or as the OS user `postgres` (PostgreSQL).

## Requirements

- Debian Linux, bash, `flock`, `gzip`, `runuser`
- MariaDB/MySQL: `mariadb` and `mariadb-dump` (client package), root login via unix socket
- PostgreSQL: `psql` and `pg_dump` (client package), peer login as the OS user `postgres`
- Runs as root

## Installation

See [INSTALL.md](INSTALL.md).

## Configuration

Copy `db-dump.config.example` to `db-dump.config` and edit it (`chmod 660`). The example file documents every parameter. The config must never be committed (it is in `.gitignore`).

| Parameter | Meaning | Default |
|---|---|---|
| `DB_TYPE` | `mysql` or `postgres` (required) | none |
| `DUMP_DIR` | Target directory, must exist (required) | none |
| `EXCLUDE_DBS` | Additional databases to skip | empty |
| `KEEP_DUMPS` | Dumps to keep per database | `2` |
| `SYSTEM_DBS_MYSQL` / `SYSTEM_DBS_POSTGRES` | System databases that are never dumped | built-in names |
| `MYSQL_CLIENT` / `MYSQL_DUMP` | Client and dump programs | `mariadb` / `mariadb-dump` |
| `MYSQL_DUMP_OPTS` | Dump options | `--single-transaction --quick --routines --events --triggers --default-character-set=utf8mb4` |
| `PG_PSQL` / `PG_DUMP` / `PG_OS_USER` | PostgreSQL programs and login user | `psql` / `pg_dump` / `postgres` |
| `PG_DUMP_OPTS` | Extra `pg_dump` options | empty |
| `LOG_FILE` | Log file | `/var/log/db-dump/db-dump.log` |
| `MARKER_FILE` | Marker file | `<script dir>/last-successful` |
| `LOCK_FILE` | Lock file | `/run/lock/db-dump.lock` |

`--single-transaction` gives a consistent dump of InnoDB tables. Tables of other engines are not consistent.

## Usage

```
db-dump.sh [--dry-run] [--help]
```

| Option | Effect |
|---|---|
| `--dry-run` | Lists the databases and target files. Dumps nothing, deletes nothing, writes no marker file. |
| `--help` | Shows the help text. |

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Success |
| 1 | General error (for example a required tool is missing) |
| 2 | Wrong option |
| 3 | Config error (missing file, wrong permissions, wrong `CONFIG_VERSION`, invalid values) |
| 4 | Another instance is already running |
| 5 | No database connection or no database to dump |
| 6 | At least one database could not be dumped |

## Monitoring

After a fully successful run the script writes the marker file `last-successful` (path: `MARKER_FILE`) with the current time. It is never written after an error or on `--dry-run`. Monitor the age of this file and raise an alarm when it gets too old.

## Logging

Every run is appended to `LOG_FILE` with timestamp and level, starting with a `START` line and ending with `END (exit N)`. Rotation is done by logrotate (see [INSTALL.md](INSTALL.md)).
