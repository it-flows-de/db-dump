#!/usr/bin/env bash
#===============================================================================
# Name:         db-dump.sh
# Author:       flo.alt@it-flows.de
# Date:         2026-11-30
# Purpose:      Dump all databases of a locally installed MariaDB/MySQL or
#               PostgreSQL instance, one compressed file per database.
# Usage:        db-dump.sh [--dry-run] [--help]
#                 --dry-run  list the databases and target files, dump nothing,
#                            delete nothing, do not write the marker file
#                 --help     show this help
# Requires:     bash, flock, gzip, runuser (part of util-linux); runs as root
#                 mysql:    mariadb, mariadb-dump (root login via unix socket)
#                 postgres: psql, pg_dump (login as the OS user "postgres")
# Exit codes:   0 ok | 1 error | 2 usage | 3 config | 4 already running
#               5 database connection failed or no database found
#               6 at least one database could not be dumped
#===============================================================================

set -euo pipefail

# Cron starts with a minimal PATH, but runuser lives in /usr/sbin
PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

VERSION="1.0.0"
REQUIRED_CONFIG_VERSION="1"

# The only paths derived in the script: its own directory and, by convention,
# the config next to it. Every other path comes from the config.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_NAME="$(basename "${BASH_SOURCE[0]}" .sh)"
CONFIG_FILE="${SCRIPT_DIR}/${SCRIPT_NAME}.config"

# --- Exit codes ---
EXIT_OK=0
EXIT_ERROR=1
EXIT_USAGE=2
EXIT_CONFIG=3
EXIT_LOCKED=4
EXIT_NO_DB=5
EXIT_DUMP_FAILED=6

DRY_RUN=0

# Print the usage text
usage() {
    cat <<EOF
Usage: ${SCRIPT_NAME}.sh [--dry-run] [--help]

Dumps all databases of a local MariaDB/MySQL or PostgreSQL instance,
one gzip-compressed file per database. Settings: ${SCRIPT_NAME}.config

  --dry-run   list databases and target files, change nothing
  --help      show this help
EOF
}

# Write one log line with timestamp and level.
# Before the config is loaded there is no LOG_FILE yet, so fall back to stderr.
log() {
    local line
    line="$(printf '%s [%s] %s' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" "$2")"
    if [[ -n "${LOG_FILE:-}" ]] && printf '%s\n' "${line}" >> "${LOG_FILE}" 2>/dev/null; then
        return 0
    fi
    printf '%s\n' "${line}" >&2
}

# Log an error and terminate with the given exit code
die() {
    log "ERROR" "$2"
    exit "$1"
}

# Abort unless file exists and has the expected octal permissions
check_file() {
    local file="$1" expected="$2" actual
    [[ -f "${file}" ]] || die "${EXIT_CONFIG}" "Missing file: ${file}"
    actual="$(stat -c '%a' "${file}")"
    [[ "${actual}" == "${expected}" ]] \
        || die "${EXIT_CONFIG}" "Wrong permissions on ${file}: ${actual} (expected ${expected})"
}

# Always log the end of the run together with the exit code
on_exit() {
    local rc=$?
    log "INFO" "END (exit ${rc})"
}

# Print all database names of the instance, one per line
list_databases() {
    case "${DB_TYPE}" in
        mysql)
            "${MYSQL_CLIENT}" --batch --skip-column-names -e 'SHOW DATABASES'
            ;;
        postgres)
            runuser -u "${PG_OS_USER}" -- "${PG_PSQL}" -X -At -d postgres \
                -c 'SELECT datname FROM pg_database WHERE datistemplate = false ORDER BY 1'
            ;;
    esac
}

# Dump one database to stdout (plain SQL, no CREATE DATABASE statement)
dump_to_stdout() {
    local db="$1"
    local -a opts
    case "${DB_TYPE}" in
        mysql)
            read -r -a opts <<< "${MYSQL_DUMP_OPTS}"
            "${MYSQL_DUMP}" "${opts[@]}" "${db}"
            ;;
        postgres)
            read -r -a opts <<< "${PG_DUMP_OPTS}"
            runuser -u "${PG_OS_USER}" -- "${PG_DUMP}" "${opts[@]}" -d "${db}"
            ;;
    esac
}

# Dump one database into ${DUMP_DIR}/<db>/<db>_<timestamp>.sql.gz.
# The file is written under a temporary name and only renamed after gzip -t
# succeeded, so a broken dump never replaces or looks like a good one.
dump_database() {
    local db="$1" dir final tmp err
    dir="${DUMP_DIR}/${db}"
    final="${dir}/${db}_${RUN_TS}.sql.gz"
    tmp="${final}.tmp"
    err="${final}.err"

    mkdir -p "${dir}"
    if dump_to_stdout "${db}" 2> "${err}" | gzip -c > "${tmp}" \
            && gzip -t "${tmp}" 2>> "${err}"; then
        mv -f "${tmp}" "${final}"
        rm -f "${err}"
        log "INFO" "Dumped ${db} -> ${final} ($(stat -c '%s' "${final}") bytes)"
        return 0
    fi

    # Failure: log the client's error output, remove the partial files
    while IFS= read -r line; do
        log "ERROR" "${db}: ${line}"
    done < "${err}"
    rm -f "${tmp}" "${err}"
    return 1
}

# Keep only the newest KEEP_DUMPS dumps of one database (names sort by timestamp)
prune_old_dumps() {
    local db="$1" dir="${DUMP_DIR}/$1" i count
    local -a files
    shopt -s nullglob
    files=( "${dir}/${db}"_????-??-??_??????.sql.gz )
    shopt -u nullglob
    count=${#files[@]}
    for (( i = 0; i < count - KEEP_DUMPS; i++ )); do
        rm -f -- "${files[i]}"
        log "INFO" "Removed old dump: ${files[i]}"
    done
}

# --- Parse options (before anything is logged) ---
for arg in "$@"; do
    case "${arg}" in
        --dry-run) DRY_RUN=1 ;;
        --help|-h) usage; exit "${EXIT_OK}" ;;
        *)         echo "Unknown option: ${arg}" >&2; usage >&2; exit "${EXIT_USAGE}" ;;
    esac
done

# --- Startup ---
trap on_exit EXIT

# Dumps contain all data: files 600, directories 700
umask 077
# Work from / so the database OS user can always read the current directory
cd /

# Load config (SCRIPT_DIR and SCRIPT_NAME are available inside it)
check_file "${CONFIG_FILE}" 660
# shellcheck source=/dev/null
source "${CONFIG_FILE}"

# Config must match the version this script expects
[[ "${CONFIG_VERSION:-}" == "${REQUIRED_CONFIG_VERSION}" ]] \
    || die "${EXIT_CONFIG}" "CONFIG_VERSION '${CONFIG_VERSION:-unset}' does not match required '${REQUIRED_CONFIG_VERSION}'"

log "INFO" "START (version ${VERSION}, dry-run=${DRY_RUN})"

# Prevent parallel runs (LOCK_FILE comes from the config)
exec 9>"${LOCK_FILE}"
flock -n 9 || die "${EXIT_LOCKED}" "Another instance is already running"

# --- Validate config values ---
[[ "${DB_TYPE:-}" == "mysql" || "${DB_TYPE:-}" == "postgres" ]] \
    || die "${EXIT_CONFIG}" "DB_TYPE must be 'mysql' or 'postgres' (got '${DB_TYPE:-unset}')"
[[ -n "${DUMP_DIR:-}" && -d "${DUMP_DIR}" && -w "${DUMP_DIR}" ]] \
    || die "${EXIT_CONFIG}" "DUMP_DIR '${DUMP_DIR:-unset}' does not exist or is not writable"
[[ "${KEEP_DUMPS:-}" =~ ^[1-9][0-9]*$ ]] \
    || die "${EXIT_CONFIG}" "KEEP_DUMPS must be a positive integer (got '${KEEP_DUMPS:-unset}')"

# Check that the tools of the selected database type are installed
if [[ "${DB_TYPE}" == "mysql" ]]; then
    required_tools=("${MYSQL_CLIENT}" "${MYSQL_DUMP}" gzip)
else
    required_tools=("${PG_PSQL}" "${PG_DUMP}" runuser gzip)
fi
for tool in "${required_tools[@]}"; do
    command -v "${tool}" > /dev/null 2>&1 || die "${EXIT_ERROR}" "Required tool not found: ${tool}"
done

# --- Build the list of databases to dump ---
if [[ "${DB_TYPE}" == "mysql" ]]; then
    system_dbs="${SYSTEM_DBS_MYSQL}"
else
    system_dbs="${SYSTEM_DBS_POSTGRES}"
fi
declare -A skip=()
for name in ${system_dbs} ${EXCLUDE_DBS:-}; do
    skip["${name}"]=1
done

db_output="$(list_databases)" \
    || die "${EXIT_NO_DB}" "Could not list databases (is the ${DB_TYPE} server running and reachable as root?)"

databases=()
while IFS= read -r name; do
    [[ -n "${name}" ]] || continue
    if [[ -n "${skip[${name}]:-}" ]]; then
        log "INFO" "Skipping excluded database: ${name}"
        continue
    fi
    databases+=("${name}")
done <<< "${db_output}"

(( ${#databases[@]} > 0 )) || die "${EXIT_NO_DB}" "No databases to dump after applying the exclusions"
log "INFO" "Databases to dump (${#databases[@]}): ${databases[*]}"

# --- Main logic ---
RUN_TS="$(date '+%Y-%m-%d_%H%M%S')"
failed=0
for db in "${databases[@]}"; do
    # Only plain names are allowed because the name becomes a directory and file name
    if [[ ! "${db}" =~ ^[A-Za-z0-9_.-]+$ || "${db}" == .* ]]; then
        log "ERROR" "Database name not supported, skipped: ${db}"
        failed=$((failed + 1))
        continue
    fi
    if (( DRY_RUN )); then
        log "INFO" "DRY-RUN would dump ${db} -> ${DUMP_DIR}/${db}/${db}_${RUN_TS}.sql.gz"
        continue
    fi
    if dump_database "${db}"; then
        prune_old_dumps "${db}"
    else
        failed=$((failed + 1))
    fi
done

if (( failed > 0 )); then
    die "${EXIT_DUMP_FAILED}" "${failed} of ${#databases[@]} database(s) could not be dumped"
fi

# --- Success: write marker as the very last step (MARKER_FILE from config) ---
if (( DRY_RUN )); then
    log "INFO" "Dry run finished, marker file not written"
else
    date '+%Y-%m-%d %H:%M:%S' > "${MARKER_FILE}"
fi
exit "${EXIT_OK}"
