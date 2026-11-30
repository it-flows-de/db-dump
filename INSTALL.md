# Installation: db-dump

Step-by-step deployment on a Debian Linux server. Run everything in **one terminal session** as a normal user with `sudo` rights (not as root). The variables from step 0 and step 3 only exist in the current session. If you close the terminal, repeat step 0 and the `source` line of step 3.

All blocks can be copied and pasted as they are. Example values come from `db-dump.config.example`.

## 0. Variables

```bash
SCRIPT_HOME=/usr/local/scripts
SCRIPT_NAME=db-dump
SCRIPT_DIR="${SCRIPT_HOME}/${SCRIPT_NAME}"
CONFIG_FILE="${SCRIPT_DIR}/${SCRIPT_NAME}.config"
TAG=v1.0.0
```

## 1. Prerequisites

Install git, gzip and the client tools of your database type:

```bash
# MariaDB / MySQL
sudo apt install git gzip util-linux mariadb-client

# PostgreSQL
sudo apt install git gzip util-linux postgresql-client
```

For the release way in step 2 the file `/etc/get-scriptupdate/allowed_signers` must exist, as described in your internal howtos.

The script logs in without a password: as root via the unix socket (MariaDB/MySQL, the default on Debian) or as the OS user `postgres` (PostgreSQL). Check that this works before you continue:

```bash
# MariaDB / MySQL: should list your databases
sudo mariadb -e 'SHOW DATABASES'

# PostgreSQL: should list your databases
sudo -u postgres psql -At -c 'SELECT datname FROM pg_database'
```

If MariaDB answers `Access denied for user 'root'@'localhost' (using password: NO)`, the root account only accepts a password. Enable the socket login in addition to the password (log in with your root password first):

```sql
ALTER USER 'root'@'localhost' IDENTIFIED VIA unix_socket OR mysql_native_password USING PASSWORD('<your-real-root-password>');
FLUSH PRIVILEGES;
```

Use your real password here, because the text between the quotes becomes the new password. This is the Debian default.

## 2. Script directory and files

The base directory belongs to your normal user, so no `sudo` is needed below it. Do not make it writable for other users: the script runs as root.

```bash
sudo mkdir -p "${SCRIPT_HOME}"
sudo chown "$USER": "${SCRIPT_HOME}"
```

**Release way:** clone the repository and check out the signed release tag. The checkout only runs if the signature is valid.

```bash
git clone "https://github.com/it-flows-de/${SCRIPT_NAME}.git" "${SCRIPT_DIR}"
cd "${SCRIPT_DIR}"
git -c gpg.ssh.allowedSignersFile=/etc/get-scriptupdate/allowed_signers verify-tag "${TAG}" && git checkout "${TAG}"
```

**Development way (only before the first release):** create the files yourself and paste the content from the ZIP with your editor.

```bash
mkdir -p "${SCRIPT_DIR}"
cd "${SCRIPT_DIR}"
touch "${SCRIPT_NAME}.sh" "${SCRIPT_NAME}.config.example" .gitignore
chmod 755 "${SCRIPT_NAME}.sh"
```

After the first release the directory is converted to a git clone once, as described in your internal howtos.

## 3. Configuration

```bash
cd "${SCRIPT_DIR}"
cp "${SCRIPT_NAME}.config.example" "${SCRIPT_NAME}.config"
vi "${SCRIPT_NAME}.config"
chmod 660 "${SCRIPT_NAME}.config"
source "${CONFIG_FILE}"
echo "DB_TYPE=${DB_TYPE} DUMP_DIR=${DUMP_DIR} KEEP_DUMPS=${KEEP_DUMPS}"
echo "LOG_FILE=${LOG_FILE}"
echo "MARKER_FILE=${MARKER_FILE}"
```

The `echo` lines show the values of this script. Empty values mean the config is incomplete. At least `DB_TYPE` and `DUMP_DIR` must be set.

## 4. Directories

The script does not create the dump directory, so a missing mount is noticed. First check that the path lies on the intended disk, then create it:

```bash
findmnt -T "${DUMP_DIR%/*}"
sudo mkdir -p "${DUMP_DIR}"
sudo chmod 700 "${DUMP_DIR}"
sudo mkdir -p "$(dirname "${LOG_FILE}")"
```

## 5. Secrets

This script needs no secrets file. There are no database passwords to store.

## 6. Log rotation

```bash
sudo tee "/etc/logrotate.d/${SCRIPT_NAME}" > /dev/null <<EOF
${LOG_FILE} {
    daily
    rotate 30
    compress
    delaycompress
    missingok
    notifempty
    create 660 root adm
}
EOF
sudo chown root:root "/etc/logrotate.d/${SCRIPT_NAME}"
sudo chmod 644 "/etc/logrotate.d/${SCRIPT_NAME}"
sudo logrotate -d "/etc/logrotate.d/${SCRIPT_NAME}"
```

`rotate 30` with `daily` keeps 30 days of logs. Adjust both values if you need a different history.

## 7. Test

Show the help, then do a dry run (lists the databases, dumps nothing, writes no marker file):

```bash
sudo "${SCRIPT_DIR}/${SCRIPT_NAME}.sh" --help
sudo "${SCRIPT_DIR}/${SCRIPT_NAME}.sh" --dry-run
sudo tail -n 20 "${LOG_FILE}"
```

Real run, then check the result:

```bash
sudo "${SCRIPT_DIR}/${SCRIPT_NAME}.sh"; echo "exit code: $?"
sudo tail -n 20 "${LOG_FILE}"
sudo ls -lR "${DUMP_DIR}"
sudo cat "${MARKER_FILE}"
```

Optional, recommended once: check that a dump is readable.

```bash
# Replace <db> with one of your databases
sudo sh -c 'zcat "$1"/<db>/<db>_*.sql.gz | head -n 20' _ "${DUMP_DIR}"
```

To restore, create an empty database first and load the dump into it:

```bash
# MariaDB / MySQL
sudo sh -c 'zcat <dumpfile> | mariadb <db>'

# PostgreSQL
sudo sh -c 'zcat <dumpfile> | runuser -u postgres -- psql -X -d <db>'
```

## 8. Cron

The job runs as root, once a day, **not at midnight** (logrotate runs around then). The redirect catches errors that happen before the config is loaded, so they end up in the log as well. The log path appears twice on purpose: once in the config, once here.

```bash
( sudo crontab -l 2>/dev/null; echo "30 2 * * * ${SCRIPT_DIR}/${SCRIPT_NAME}.sh >> ${LOG_FILE} 2>&1" ) | sudo crontab -
sudo crontab -l
```

## 9. Monitoring

The script writes the marker file only after a fully successful run. Set up a check in your monitoring that raises an alarm when the file gets too old (for example older than 2 days for a daily job). Show the path to enter:

```bash
echo "${MARKER_FILE}"
```

## Troubleshooting

| Exit code | Meaning | What to check |
|---|---|---|
| 1 | General error | Log file; required client tools installed (step 1) |
| 2 | Wrong option | `--help` |
| 3 | Config error | `chmod 660` on the config, `CONFIG_VERSION`, `DB_TYPE`, `DUMP_DIR` exists and is writable, `KEEP_DUMPS` is a number |
| 4 | Already running | Another run is still active; check `ps` before you retry |
| 5 | No database access or no database found | Is the server running? Does the login from step 1 work? Exclusions too broad? |
| 6 | At least one dump failed | Log file shows the database and the error message; free disk space on `DUMP_DIR` |
