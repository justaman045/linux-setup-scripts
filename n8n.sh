#!/usr/bin/env bash

# ============================================================
# Portable n8n + Podman Manager
#
# Everything belonging to THIS n8n installation is stored
# inside the directory containing this script.
#
# Example:
#
#   /home/athena/n8n/n8n.sh
#
# Creates:
#
#   /home/athena/n8n/
#   ├── n8n.sh
#   ├── .env
#   ├── data/
#   ├── backups/
#   ├── logs/
#   └── .podman/
#
# No hard-coded installation path is used.
# ============================================================

set -Eeuo pipefail

# ============================================================
# SCRIPT / BASE DIRECTORY
# ============================================================

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"
BASE_DIR="$(dirname "$SCRIPT_PATH")"

# ============================================================
# DIRECTORIES
# ============================================================

DATA_DIR="$BASE_DIR/data"
BACKUP_DIR="$BASE_DIR/backups"
LOG_DIR="$BASE_DIR/logs"

PODMAN_DIR="$BASE_DIR/.podman"
PODMAN_STORAGE="$PODMAN_DIR/storage"
PODMAN_RUN="$PODMAN_DIR/run"
PODMAN_TMP="$PODMAN_DIR/tmp"

ENV_FILE="$BASE_DIR/.env"

# ============================================================
# CONTAINER SETTINGS
# ============================================================

CONTAINER_NAME="n8n"

N8N_CONTAINER_DATA="/home/node/.n8n"

DEFAULT_IMAGE="docker.io/n8nio/n8n:latest"

# Container configuration version.
#
# If you replace this script with a newer version that changes
# the container configuration, increment this number.
CONTAINER_CONFIG_VERSION="2"

# ============================================================
# HOST USER
# ============================================================

HOST_UID="$(id -u)"
HOST_GID="$(id -g)"

# ============================================================
# COLORS
# ============================================================

if [[ -t 1 ]]; then
    RED='\033[0;31m'
    GREEN='\033[0;32m'
    YELLOW='\033[1;33m'
    BLUE='\033[0;34m'
    CYAN='\033[0;36m'
    RESET='\033[0m'
else
    RED=''
    GREEN=''
    YELLOW=''
    BLUE=''
    CYAN=''
    RESET=''
fi

# ============================================================
# OUTPUT HELPERS
# ============================================================

info() {
    echo -e "${BLUE}[INFO]${RESET} $*"
}

success() {
    echo -e "${GREEN}[OK]${RESET} $*"
}

warning() {
    echo -e "${YELLOW}[WARN]${RESET} $*"
}

error() {
    echo -e "${RED}[ERROR]${RESET} $*" >&2
}

die() {
    error "$*"
    exit 1
}

# ============================================================
# DEPENDENCIES
# ============================================================

check_dependencies() {

    command -v podman >/dev/null 2>&1 || \
        die "Podman is not installed."

    command -v readlink >/dev/null 2>&1 || \
        die "readlink is required."

    command -v curl >/dev/null 2>&1 || \
        die "curl is required."

    command -v tar >/dev/null 2>&1 || \
        die "tar is required."
}

# ============================================================
# DIRECTORY CREATION
# ============================================================

create_directories() {

    mkdir -p "$DATA_DIR"
    mkdir -p "$BACKUP_DIR"
    mkdir -p "$LOG_DIR"

    mkdir -p "$PODMAN_DIR"
    mkdir -p "$PODMAN_STORAGE"
    mkdir -p "$PODMAN_RUN"
    mkdir -p "$PODMAN_TMP"

    # Do NOT chmod/chown DATA_DIR.
    #
    # Podman manages its ownership using:
    #
    #   --userns=keep-id:uid=1000,gid=1000
    #   :Z,U
    #
    # This prevents the previous EACCES problem.

    chmod 700 "$BACKUP_DIR" 2>/dev/null || true
    chmod 700 "$LOG_DIR" 2>/dev/null || true
    chmod 700 "$PODMAN_DIR" 2>/dev/null || true
}

# ============================================================
# ENV FILE
# ============================================================

create_env_file() {

    if [[ -f "$ENV_FILE" ]]; then
        return
    fi

    info "Creating .env..."

    local encryption_key

    if command -v openssl >/dev/null 2>&1; then
        encryption_key="$(openssl rand -hex 32)"
    else
        encryption_key="$(od -An -N32 -tx1 /dev/urandom | tr -d ' \n')"
    fi

    cat > "$ENV_FILE" <<EOF
# ============================================================
# n8n configuration
# ============================================================

N8N_IMAGE=$DEFAULT_IMAGE

N8N_PORT=5678

N8N_HOST=localhost
N8N_PROTOCOL=http

N8N_EDITOR_BASE_URL=http://localhost:5678/
WEBHOOK_URL=http://localhost:5678/

GENERIC_TIMEZONE=Asia/Kolkata
TZ=Asia/Kolkata

N8N_SECURE_COOKIE=false

N8N_DIAGNOSTICS_ENABLED=false
N8N_PERSONALIZATION_ENABLED=false

N8N_ENFORCE_SETTINGS_FILE_PERMISSIONS=true

N8N_ENCRYPTION_KEY=$encryption_key
EOF

    chmod 600 "$ENV_FILE"

    success ".env created."
}

# ============================================================
# LOAD ENVIRONMENT
# ============================================================

load_env() {

    [[ -f "$ENV_FILE" ]] || \
        die "Missing .env file: $ENV_FILE"

    # shellcheck disable=SC1090
    source "$ENV_FILE"

    : "${N8N_IMAGE:?N8N_IMAGE is missing from .env}"
    : "${N8N_PORT:?N8N_PORT is missing from .env}"
}

# ============================================================
# LOCAL PODMAN WRAPPER
#
# This is critical:
#
# --root
# --runroot
# --tmpdir
#
# force this installation to keep its Podman storage inside
# BASE_DIR instead of the normal Podman storage location.
# ============================================================

podman_local() {

    podman \
        --root "$PODMAN_STORAGE" \
        --runroot "$PODMAN_RUN" \
        --tmpdir "$PODMAN_TMP" \
        "$@"
}

# ============================================================
# CONTAINER HELPERS
# ============================================================

container_exists() {

    podman_local container exists "$CONTAINER_NAME" 2>/dev/null
}

container_running() {

    [[ "$(podman_local inspect \
        --format '{{.State.Running}}' \
        "$CONTAINER_NAME" 2>/dev/null || true)" == "true" ]]
}

container_config_version() {

    if ! container_exists; then
        echo ""
        return
    fi

    podman_local inspect \
        --format '{{index .Config.Labels "com.openai.n8n.config-version"}}' \
        "$CONTAINER_NAME" \
        2>/dev/null || true
}

# ============================================================
# REMOVE CONTAINER
#
# IMPORTANT:
# This removes ONLY the container.
#
# ~/n8n/data remains untouched.
# ============================================================

remove_container_only() {

    if ! container_exists; then
        return
    fi

    if container_running; then
        info "Stopping existing n8n container..."
        podman_local stop "$CONTAINER_NAME" >/dev/null 2>&1 || true
    fi

    info "Removing existing n8n container..."

    podman_local rm "$CONTAINER_NAME" >/dev/null

    success "Old container removed."
}

# ============================================================
# PULL IMAGE
# ============================================================

pull_image() {

    info "Pulling n8n image:"
    echo "  $N8N_IMAGE"

    podman_local pull "$N8N_IMAGE"

    success "Image ready."
}

# ============================================================
# CREATE CONTAINER
# ============================================================

create_container() {

    if container_exists; then
        warning "Container already exists."

        local existing_version
        existing_version="$(container_config_version)"

        if [[ "$existing_version" != "$CONTAINER_CONFIG_VERSION" ]]; then

            warning "Existing container uses an older configuration."

            remove_container_only

        else

            return

        fi
    fi

    info "Creating n8n container..."

    podman_local create \
        --name "$CONTAINER_NAME" \
        --hostname "$CONTAINER_NAME" \
        --userns="keep-id:uid=1000,gid=1000" \
        --publish "${N8N_PORT}:5678" \
        --env-file "$ENV_FILE" \
        --label "com.openai.n8n.config-version=$CONTAINER_CONFIG_VERSION" \
        --label "com.openai.n8n.base-dir=$BASE_DIR" \
        --volume "$DATA_DIR:$N8N_CONTAINER_DATA:Z,U" \
        "$N8N_IMAGE"

    success "Container created."
}

# ============================================================
# START CONTAINER
# ============================================================

start_container() {

    if ! container_exists; then

        info "Container does not exist."

        pull_image
        create_container

    fi

    if container_running; then
        warning "n8n container is already running."
        return 0
    fi

    info "Starting n8n..."

    podman_local start "$CONTAINER_NAME" >/dev/null

    success "Container started."
}

# ============================================================
# WAIT FOR N8N
# ============================================================

wait_for_n8n() {

    local max_attempts=60
    local attempt=1

    echo

    info "Waiting for n8n to become ready..."

    while (( attempt <= max_attempts )); do

        # If container died, stop waiting immediately.
        if ! container_running; then

            error "The n8n container stopped during startup."

            echo
            echo "===== n8n logs ====="

            podman_local logs \
                --tail 100 \
                "$CONTAINER_NAME" || true

            echo
            return 1
        fi

        # n8n health endpoint
        if curl \
            --silent \
            --show-error \
            --fail \
            --max-time 3 \
            "http://127.0.0.1:${N8N_PORT}/healthz" \
            >/dev/null 2>&1; then

            echo

            success "n8n is ready."

            echo
            echo "URL:"
            echo "  http://localhost:${N8N_PORT}"

            echo

            return 0
        fi

        printf "\r${BLUE}[INFO]${RESET} Waiting for n8n... %2d/%d" \
            "$attempt" \
            "$max_attempts"

        sleep 2

        ((attempt++))

    done

    echo
    echo

    error "n8n did not become ready."

    echo
    echo "===== LAST 100 LOG LINES ====="

    podman_local logs \
        --tail 100 \
        "$CONTAINER_NAME" || true

    echo

    return 1
}

# ============================================================
# RUN
# ============================================================

run_n8n() {

    create_directories
    create_env_file
    load_env

    create_container
    start_container

    wait_for_n8n
}

# ============================================================
# STOP
# ============================================================

stop_n8n() {

    if ! container_exists; then
        warning "n8n container does not exist."
        return
    fi

    if ! container_running; then
        warning "n8n is already stopped."
        return
    fi

    info "Stopping n8n..."

    podman_local stop "$CONTAINER_NAME" >/dev/null

    success "n8n stopped."
}

# ============================================================
# RESTART
# ============================================================

restart_n8n() {

    if ! container_exists; then
        die "n8n container does not exist."
    fi

    info "Restarting n8n..."

    podman_local restart "$CONTAINER_NAME" >/dev/null

    wait_for_n8n
}

# ============================================================
# STATUS
# ============================================================

status_n8n() {

    echo
    echo "============================================================"
    echo "                         n8n STATUS"
    echo "============================================================"
    echo

    echo "Installation:"
    echo "  $BASE_DIR"

    echo

    echo "Script:"
    echo "  $SCRIPT_PATH"

    echo

    echo "n8n data:"
    echo "  $DATA_DIR"

    echo

    echo "Backups:"
    echo "  $BACKUP_DIR"

    echo

    echo "Logs:"
    echo "  $LOG_DIR"

    echo

    echo "Podman storage:"
    echo "  $PODMAN_STORAGE"

    echo

    echo "Container:"

    if ! container_exists; then
        echo "  NOT CREATED"
        echo
        return
    fi

    local state

    state="$(podman_local inspect \
        --format '{{.State.Status}}' \
        "$CONTAINER_NAME")"

    echo "  Name       : $CONTAINER_NAME"
    echo "  State      : $state"
    echo "  Image      : $N8N_IMAGE"
    echo "  Port       : $N8N_PORT"
    echo "  Config     : $(container_config_version)"

    echo

    echo "URL:"
    echo "  http://localhost:${N8N_PORT}"

    echo
}

# ============================================================
# HEALTH CHECK
# ============================================================

health_n8n() {

    if ! container_exists; then
        die "n8n container does not exist."
    fi

    if ! container_running; then
        die "n8n container is not running."
    fi

    if curl \
        --silent \
        --show-error \
        --fail \
        --max-time 10 \
        "http://127.0.0.1:${N8N_PORT}/healthz" \
        >/dev/null; then

        success "n8n health check passed."

        return 0

    fi

    error "n8n health check failed."

    echo
    echo "===== n8n logs ====="

    podman_local logs \
        --tail 100 \
        "$CONTAINER_NAME" || true

    return 1
}

# ============================================================
# LOGS
# ============================================================

logs_n8n() {

    container_exists || \
        die "n8n container does not exist."

    podman_local logs \
        --follow \
        "$CONTAINER_NAME"
}

# ============================================================
# LAST LOGS
# ============================================================

logs_last() {

    container_exists || \
        die "n8n container does not exist."

    local count="${1:-100}"

    podman_local logs \
        --tail "$count" \
        "$CONTAINER_NAME"
}

# ============================================================
# SAVE LOGS
# ============================================================

save_logs() {

    container_exists || \
        die "n8n container does not exist."

    local timestamp

    timestamp="$(date '+%Y-%m-%d_%H-%M-%S')"

    local log_file

    log_file="$LOG_DIR/n8n_${timestamp}.log"

    podman_local logs \
        "$CONTAINER_NAME" \
        > "$log_file" 2>&1 || true

    chmod 600 "$log_file" 2>/dev/null || true

    success "Logs saved:"
    echo "  $log_file"
}

# ============================================================
# CONTAINER SHELL
# ============================================================

shell_n8n() {

    container_exists || \
        die "n8n container does not exist."

    if ! container_running; then
        die "n8n container is not running."
    fi

    podman_local exec \
        -it \
        "$CONTAINER_NAME" \
        /bin/sh
}

# ============================================================
# EXEC
# ============================================================

exec_n8n() {

    container_exists || \
        die "n8n container does not exist."

    if ! container_running; then
        die "n8n container is not running."
    fi

    shift

    [[ $# -gt 0 ]] || \
        die "Usage: ./n8n.sh exec <command>"

    podman_local exec \
        -it \
        "$CONTAINER_NAME" \
        "$@"
}

# ============================================================
# VERSION
# ============================================================

version_n8n() {

    echo
    echo "Configured image:"
    echo "  $N8N_IMAGE"

    if container_exists && container_running; then

        echo
        echo "Installed n8n version:"

        podman_local exec \
            "$CONTAINER_NAME" \
            n8n \
            --version \
            2>/dev/null || true

    fi

    echo
}

# ============================================================
# UPDATE
# ============================================================

update_n8n() {

    load_env

    info "Updating n8n..."

    pull_image

    remove_container_only

    create_container

    start_container

    wait_for_n8n
}

# ============================================================
# BACKUP
# ============================================================

backup_n8n() {

    create_directories

    local timestamp

    timestamp="$(date '+%Y-%m-%d_%H-%M-%S')"

    local backup_file

    backup_file="$BACKUP_DIR/n8n_${timestamp}.tar.gz"

    if container_running; then

        warning "n8n is currently running."

        echo
        echo "For the safest SQLite backup, stop n8n before backing up."
        echo

        read -r -p "Stop n8n for the backup? [Y/n]: " answer

        if [[ -z "$answer" || "$answer" =~ ^[Yy]$ ]]; then

            info "Stopping n8n..."

            podman_local stop "$CONTAINER_NAME" >/dev/null

            local restart_after_backup=true

        else

            local restart_after_backup=false

            warning "Creating backup while n8n is running."

        fi

    else

        local restart_after_backup=false

    fi

    info "Creating backup..."

    tar \
        -czf "$backup_file" \
        -C "$BASE_DIR" \
        data

    chmod 600 "$backup_file" 2>/dev/null || true

    success "Backup created:"
    echo "  $backup_file"

    if [[ "$restart_after_backup" == true ]]; then

        echo

        info "Starting n8n again..."

        podman_local start "$CONTAINER_NAME" >/dev/null

        wait_for_n8n

    fi
}

# ============================================================
# RESTORE
# ============================================================

restore_n8n() {

    local backup_file="${1:-}"

    [[ -n "$backup_file" ]] || \
        die "Usage: ./n8n.sh restore <backup.tar.gz>"

    [[ -f "$backup_file" ]] || \
        die "Backup file does not exist: $backup_file"

    if container_running; then
        die "Stop n8n before restoring a backup."
    fi

    echo
    warning "This will replace:"
    echo "  $DATA_DIR"
    echo

    read -r -p "Continue? [y/N]: " answer

    [[ "$answer" =~ ^[Yy]$ ]] || {
        echo "Restore cancelled."
        exit 0
    }

    # Create safety backup first.
    local safety_backup

    safety_backup="$BACKUP_DIR/pre_restore_$(date '+%Y-%m-%d_%H-%M-%S').tar.gz"

    if [[ -d "$DATA_DIR" ]]; then

        info "Creating safety backup..."

        tar \
            -czf "$safety_backup" \
            -C "$BASE_DIR" \
            data

        chmod 600 "$safety_backup" 2>/dev/null || true

    fi

    info "Removing current data..."

    rm -rf "$DATA_DIR"

    mkdir -p "$DATA_DIR"

    info "Restoring backup..."

    tar \
        -xzf "$backup_file" \
        -C "$BASE_DIR"

    success "Restore completed."

    echo
    echo "Safety backup:"
    echo "  $safety_backup"
}

# ============================================================
# REMOVE CONTAINER
#
# Container removed.
# Data remains.
# ============================================================

remove_n8n() {

    if ! container_exists; then
        warning "n8n container does not exist."
        return
    fi

    if container_running; then
        die "Stop n8n first:"
        echo "  ./n8n.sh stop"
    fi

    podman_local rm "$CONTAINER_NAME"

    success "n8n container removed."

    echo
    echo "Your n8n data remains at:"
    echo "  $DATA_DIR"
}

# ============================================================
# DISK USAGE
# ============================================================

disk_usage() {

    echo
    echo "============================================================"
    echo "                       DISK USAGE"
    echo "============================================================"
    echo

    echo "Entire installation:"
    du -sh "$BASE_DIR" 2>/dev/null || true

    echo

    echo "n8n data:"
    du -sh "$DATA_DIR" 2>/dev/null || true

    echo

    echo "Podman storage:"
    du -sh "$PODMAN_DIR" 2>/dev/null || true

    echo

    echo "Backups:"
    du -sh "$BACKUP_DIR" 2>/dev/null || true

    echo

    echo "Logs:"
    du -sh "$LOG_DIR" 2>/dev/null || true

    echo
}

# ============================================================
# PRUNE
# ============================================================

prune_n8n() {

    info "Removing unused containers..."

    podman_local container prune -f

    echo

    info "Removing unused images..."

    podman_local image prune -f

    success "Cleanup completed."
}

# ============================================================
# RESET DATA
#
# Useful if a previous broken version of this script created
# incorrectly owned data.
#
# Container is removed.
# Data is deleted.
# Podman storage remains.
# ============================================================

reset_data() {

    if container_running; then

        info "Stopping n8n..."

        podman_local stop "$CONTAINER_NAME" >/dev/null 2>&1 || true

    fi

    if container_exists; then

        info "Removing container..."

        podman_local rm "$CONTAINER_NAME" >/dev/null 2>&1 || true

    fi

    echo
    warning "This will DELETE:"
    echo "  $DATA_DIR"
    echo

    read -r -p "Type DELETE to continue: " answer

    [[ "$answer" == "DELETE" ]] || {
        echo "Cancelled."
        exit 0
    }

    info "Removing old n8n data..."

    # Try normal removal first.
    if ! rm -rf "$DATA_DIR" 2>/dev/null; then

        warning "Host permissions prevent normal removal."
        info "Using Podman user namespace to remove the old data..."

        podman unshare rm -rf "$DATA_DIR"
    fi

    mkdir -p "$DATA_DIR"

    success "n8n data reset."
}

# ============================================================
# DESTROY EVERYTHING
#
# Removes:
#
# - container
# - data
# - backups
# - logs
# - local Podman image/storage
#
# This does NOT remove n8n.sh itself.
# ============================================================

destroy_n8n() {

    echo
    warning "THIS WILL DELETE THE ENTIRE n8n INSTALLATION DATA."
    echo

    echo "Installation:"
    echo "  $BASE_DIR"
    echo

    echo "Will remove:"
    echo "  - n8n container"
    echo "  - n8n data"
    echo "  - backups"
    echo "  - logs"
    echo "  - local Podman image/storage"
    echo

    read -r -p "Type DELETE to continue: " answer

    [[ "$answer" == "DELETE" ]] || {
        echo "Cancelled."
        exit 0
    }

    if container_exists; then

        info "Removing n8n container..."

        podman_local rm \
            --force \
            "$CONTAINER_NAME" \
            >/dev/null 2>&1 || true

    fi

    info "Removing n8n data..."

    if ! rm -rf "$DATA_DIR" 2>/dev/null; then
        podman unshare rm -rf "$DATA_DIR" 2>/dev/null || true
    fi

    info "Removing backups..."

    rm -rf "$BACKUP_DIR"

    info "Removing logs..."

    rm -rf "$LOG_DIR"

    info "Removing local Podman storage..."

    rm -rf "$PODMAN_DIR"

    success "n8n installation data removed."

    echo
    echo "The script itself remains:"
    echo "  $SCRIPT_PATH"
}

# ============================================================
# HELP
# ============================================================

show_help() {

    cat <<EOF

============================================================
                 Portable n8n Manager
============================================================

Installation:
  $BASE_DIR

Everything belonging to this n8n installation:
  $BASE_DIR

------------------------------------------------------------
START / STOP
------------------------------------------------------------

  ./n8n.sh run
      Create and start n8n

  ./n8n.sh start
      Start n8n

  ./n8n.sh stop
      Stop n8n

  ./n8n.sh restart
      Restart n8n

------------------------------------------------------------
STATUS
------------------------------------------------------------

  ./n8n.sh status
      Show installation and container status

  ./n8n.sh health
      Check whether n8n is actually responding

------------------------------------------------------------
LOGS
------------------------------------------------------------

  ./n8n.sh logs
      Follow live n8n logs

  ./n8n.sh logs-last
      Show last 100 log lines

  ./n8n.sh logs-last 500
      Show last 500 log lines

  ./n8n.sh save-logs
      Save logs under ./logs/

------------------------------------------------------------
CONTAINER
------------------------------------------------------------

  ./n8n.sh shell
      Open shell inside n8n

  ./n8n.sh exec <command>
      Execute command inside n8n

  ./n8n.sh version
      Show n8n version

------------------------------------------------------------
MAINTENANCE
------------------------------------------------------------

  ./n8n.sh update
      Pull latest n8n image and recreate container

  ./n8n.sh backup
      Backup n8n data

  ./n8n.sh restore <backup.tar.gz>
      Restore n8n data

  ./n8n.sh disk
      Show disk usage

  ./n8n.sh prune
      Remove unused local Podman resources

  ./n8n.sh remove
      Remove container but keep data

  ./n8n.sh reset-data
      Delete n8n data and recreate empty data directory

  ./n8n.sh destroy
      Delete ALL n8n data, images and containers

------------------------------------------------------------
URL
------------------------------------------------------------

  http://localhost:${N8N_PORT:-5678}

============================================================

EOF
}

# ============================================================
# MAIN
# ============================================================

main() {

    check_dependencies

    create_directories

    create_env_file

    load_env

    local command="${1:-help}"

    case "$command" in

        run)
            run_n8n
            ;;

        start)
            start_container

            if container_running; then
                wait_for_n8n
            fi
            ;;

        stop)
            stop_n8n
            ;;

        restart)
            restart_n8n
            ;;

        status)
            status_n8n
            ;;

        health)
            health_n8n
            ;;

        logs)
            logs_n8n
            ;;

        logs-last)
            logs_last "${2:-100}"
            ;;

        save-logs)
            save_logs
            ;;

        shell)
            shell_n8n
            ;;

        exec)
            exec_n8n "$@"
            ;;

        version)
            version_n8n
            ;;

        update)
            update_n8n
            ;;

        backup)
            backup_n8n
            ;;

        restore)
            restore_n8n "${2:-}"
            ;;

        remove)
            remove_n8n
            ;;

        disk)
            disk_usage
            ;;

        prune)
            prune_n8n
            ;;

        reset-data)
            reset_data
            ;;

        destroy)
            destroy_n8n
            ;;

        help|-h|--help)
            show_help
            ;;

        *)
            error "Unknown command: $command"
            echo
            show_help
            exit 1
            ;;

    esac
}

main "$@"
