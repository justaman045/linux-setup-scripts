#!/usr/bin/env bash

# ============================================================
# Portable Hermes + Podman Manager
#
# Everything belonging to THIS Hermes installation is stored
# inside the directory containing this script.
#
# Example:
#
#   /home/athena/hermes/hermes.sh
#
# Creates:
#
#   /home/athena/hermes/
#   ├── hermes.sh
#   ├── .env
#   ├── data/
#   ├── backups/
#   ├── logs/
#   └── .podman/
#
# No hard-coded installation path is used.
#
# NOTE: This script is a newer, AI-generated addition to the
# repo and has not been tested end-to-end. Review it before
# relying on it. The container invocation mirrors the Hermes
# runner embedded in fedora-setup.sh (install_hermes).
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

CONTAINER_NAME="hermes"

HERMES_CONTAINER_DATA="/opt/data"

DEFAULT_IMAGE="docker.io/nousresearch/hermes-agent:latest"

# Container configuration version.
#
# If you replace this script with a newer version that changes
# the container configuration, increment this number.
CONTAINER_CONFIG_VERSION="1"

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

    # The Hermes container runs as root and writes to /opt/data,
    # so the host data dir must be writable. Best-effort chmod
    # with a podman-unshare fallback (the container's root can
    # bypass normal host permissions).
    chmod 777 "$DATA_DIR" 2>/dev/null || \
        podman unshare chmod 777 "$DATA_DIR" || true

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

    cat > "$ENV_FILE" <<EOF
# ============================================================
# Hermes configuration
# ============================================================

HERMES_IMAGE=$DEFAULT_IMAGE

# Host port mapped to the container's 8642 gateway port.
HERMES_PORT=8642

HERMES_API_BASE_URL=http://localhost:8642/

GENERIC_TIMEZONE=Asia/Kolkata
TZ=Asia/Kolkata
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

    : "${HERMES_IMAGE:?HERMES_IMAGE is missing from .env}"
    : "${HERMES_PORT:?HERMES_PORT is missing from .env}"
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
        --format '{{index .Config.Labels "com.openai.hermes.config-version"}}' \
        "$CONTAINER_NAME" \
        2>/dev/null || true
}

# ============================================================
# REMOVE CONTAINER
#
# IMPORTANT:
# This removes ONLY the container.
#
# hermes/data remains untouched.
# ============================================================

remove_container_only() {

    if ! container_exists; then
        return
    fi

    if container_running; then
        info "Stopping existing hermes container..."
        podman_local stop "$CONTAINER_NAME" >/dev/null 2>&1 || true
    fi

    info "Removing existing hermes container..."

    podman_local rm "$CONTAINER_NAME" >/dev/null

    success "Old container removed."
}

# ============================================================
# PULL IMAGE
# ============================================================

pull_image() {

    info "Pulling Hermes image:"
    echo "  $HERMES_IMAGE"

    podman_local pull "$HERMES_IMAGE"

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

    info "Creating hermes container..."

    podman_local create \
        --name "$CONTAINER_NAME" \
        --hostname "$CONTAINER_NAME" \
        --publish "${HERMES_PORT}:8642" \
        --env-file "$ENV_FILE" \
        --label "com.openai.hermes.config-version=$CONTAINER_CONFIG_VERSION" \
        --label "com.openai.hermes.base-dir=$BASE_DIR" \
        --volume "$DATA_DIR:$HERMES_CONTAINER_DATA:Z" \
        --shm-size=2g \
        --cap-add=SYS_ADMIN \
        "$HERMES_IMAGE" \
        gateway run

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
        warning "hermes container is already running."
        return 0
    fi

    info "Starting hermes..."

    podman_local start "$CONTAINER_NAME" >/dev/null

    success "Container started."
}

# ============================================================
# WAIT FOR HERMES
# ============================================================

wait_for_hermes() {

    local max_attempts=60
    local attempt=1

    echo

    info "Waiting for Hermes to become ready..."

    while (( attempt <= max_attempts )); do

        # If container died, stop waiting immediately.
        if ! container_running; then

            error "The hermes container stopped during startup."

            echo
            echo "===== hermes logs ====="

            podman_local logs \
                --tail 100 \
                "$CONTAINER_NAME" || true

            echo
            return 1
        fi

        # Hermes gateway port. Any HTTP response counts as up.
        if curl \
            --silent \
            --output /dev/null \
            --max-time 3 \
            "http://127.0.0.1:${HERMES_PORT}/" \
            >/dev/null 2>&1; then

            echo

            success "Hermes is ready."

            echo
            echo "URL:"
            echo "  http://localhost:${HERMES_PORT}"

            echo

            return 0
        fi

        printf "\r${BLUE}[INFO]${RESET} Waiting for Hermes... %2d/%d" \
            "$attempt" \
            "$max_attempts"

        sleep 2

        ((attempt++))

    done

    echo
    echo

    error "Hermes did not become ready."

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

run_hermes() {

    create_directories
    create_env_file
    load_env

    create_container
    start_container

    wait_for_hermes
}

# ============================================================
# STOP
# ============================================================

stop_hermes() {

    if ! container_exists; then
        warning "hermes container does not exist."
        return
    fi

    if ! container_running; then
        warning "Hermes is already stopped."
        return
    fi

    info "Stopping Hermes..."

    podman_local stop "$CONTAINER_NAME" >/dev/null

    success "Hermes stopped."
}

# ============================================================
# RESTART
# ============================================================

restart_hermes() {

    if ! container_exists; then
        die "hermes container does not exist."
    fi

    info "Restarting Hermes..."

    podman_local restart "$CONTAINER_NAME" >/dev/null

    wait_for_hermes
}

# ============================================================
# STATUS
# ============================================================

status_hermes() {

    echo
    echo "============================================================"
    echo "                       Hermes STATUS"
    echo "============================================================"
    echo

    echo "Installation:"
    echo "  $BASE_DIR"

    echo

    echo "Script:"
    echo "  $SCRIPT_PATH"

    echo

    echo "Hermes data:"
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
    echo "  Image      : $HERMES_IMAGE"
    echo "  Port       : $HERMES_PORT"
    echo "  Config     : $(container_config_version)"

    echo

    echo "URL:"
    echo "  http://localhost:${HERMES_PORT}"

    echo
}

# ============================================================
# HEALTH CHECK
# ============================================================

health_hermes() {

    if ! container_exists; then
        die "hermes container does not exist."
    fi

    if ! container_running; then
        die "hermes container is not running."
    fi

    if curl \
        --silent \
        --output /dev/null \
        --max-time 10 \
        "http://127.0.0.1:${HERMES_PORT}/" \
        >/dev/null 2>&1; then

        success "Hermes health check passed."

        return 0

    fi

    error "Hermes health check failed."

    echo
    echo "===== hermes logs ====="

    podman_local logs \
        --tail 100 \
        "$CONTAINER_NAME" || true

    return 1
}

# ============================================================
# LOGS
# ============================================================

logs_hermes() {

    container_exists || \
        die "hermes container does not exist."

    podman_local logs \
        --follow \
        "$CONTAINER_NAME"
}

# ============================================================
# LAST LOGS
# ============================================================

logs_last() {

    container_exists || \
        die "hermes container does not exist."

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
        die "hermes container does not exist."

    local timestamp

    timestamp="$(date '+%Y-%m-%d_%H-%M-%S')"

    local log_file

    log_file="$LOG_DIR/hermes_${timestamp}.log"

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

shell_hermes() {

    container_exists || \
        die "hermes container does not exist."

    if ! container_running; then
        die "hermes container is not running."
    fi

    podman_local exec \
        -it \
        "$CONTAINER_NAME" \
        /bin/bash
}

# ============================================================
# EXEC
# ============================================================

exec_hermes() {

    container_exists || \
        die "hermes container does not exist."

    if ! container_running; then
        die "hermes container is not running."
    fi

    shift

    [[ $# -gt 0 ]] || \
        die "Usage: ./hermes.sh exec <command>"

    podman_local exec \
        -it \
        "$CONTAINER_NAME" \
        "$@"
}

# ============================================================
# VERSION
# ============================================================

version_hermes() {

    echo
    echo "Configured image:"
    echo "  $HERMES_IMAGE"

    if container_exists && container_running; then

        echo
        echo "Installed Hermes version:"

        podman_local exec \
            "$CONTAINER_NAME" \
            hermes \
            --version \
            2>/dev/null || true

    fi

    echo
}

# ============================================================
# UPDATE
# ============================================================

update_hermes() {

    load_env

    info "Updating Hermes..."

    pull_image

    remove_container_only

    create_container

    start_container

    wait_for_hermes
}

# ============================================================
# BACKUP
# ============================================================

backup_hermes() {

    create_directories

    local timestamp

    timestamp="$(date '+%Y-%m-%d_%H-%M-%S')"

    local backup_file

    backup_file="$BACKUP_DIR/hermes_${timestamp}.tar.gz"

    if container_running; then

        warning "Hermes is currently running."

        echo
        echo "For the safest backup, stop Hermes before backing up."
        echo

        read -r -p "Stop Hermes for the backup? [Y/n]: " answer

        if [[ -z "$answer" || "$answer" =~ ^[Yy]$ ]]; then

            info "Stopping Hermes..."

            podman_local stop "$CONTAINER_NAME" >/dev/null

            local restart_after_backup=true

        else

            local restart_after_backup=false

            warning "Creating backup while Hermes is running."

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

        info "Starting Hermes again..."

        podman_local start "$CONTAINER_NAME" >/dev/null

        wait_for_hermes

    fi
}

# ============================================================
# RESTORE
# ============================================================

restore_hermes() {

    local backup_file="${1:-}"

    [[ -n "$backup_file" ]] || \
        die "Usage: ./hermes.sh restore <backup.tar.gz>"

    [[ -f "$backup_file" ]] || \
        die "Backup file does not exist: $backup_file"

    if container_running; then
        die "Stop Hermes before restoring a backup."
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

    # Container-written files may be root-owned; fall back to
    # podman unshare if a normal rm -rf fails.
    if ! rm -rf "$DATA_DIR" 2>/dev/null; then
        podman unshare rm -rf "$DATA_DIR"
    fi

    mkdir -p "$DATA_DIR"
    chmod 777 "$DATA_DIR" 2>/dev/null || \
        podman unshare chmod 777 "$DATA_DIR" || true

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

remove_hermes() {

    if ! container_exists; then
        warning "hermes container does not exist."
        return
    fi

    if container_running; then
        die "Stop Hermes first:"
        echo "  ./hermes.sh stop"
    fi

    podman_local rm "$CONTAINER_NAME"

    success "hermes container removed."

    echo
    echo "Your Hermes data remains at:"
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

    echo "Hermes data:"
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

prune_hermes() {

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
# Container is removed.
# Data is deleted.
# Podman storage remains.
# ============================================================

reset_data() {

    if container_running; then

        info "Stopping Hermes..."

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

    info "Removing old Hermes data..."

    # Container-written files may be root-owned; try a normal
    # removal first, then fall back to podman unshare.
    if ! rm -rf "$DATA_DIR" 2>/dev/null; then
        podman unshare rm -rf "$DATA_DIR"
    fi

    mkdir -p "$DATA_DIR"
    chmod 777 "$DATA_DIR" 2>/dev/null || \
        podman unshare chmod 777 "$DATA_DIR" || true

    success "Hermes data reset."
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
# This does NOT remove hermes.sh itself.
# ============================================================

destroy_hermes() {

    echo
    warning "THIS WILL DELETE THE ENTIRE HERMES INSTALLATION DATA."
    echo

    echo "Installation:"
    echo "  $BASE_DIR"
    echo

    echo "Will remove:"
    echo "  - hermes container"
    echo "  - Hermes data"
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

        info "Removing hermes container..."

        podman_local rm \
            --force \
            "$CONTAINER_NAME" \
            >/dev/null 2>&1 || true

    fi

    info "Removing Hermes data..."

    if ! rm -rf "$DATA_DIR" 2>/dev/null; then
        podman unshare rm -rf "$DATA_DIR" 2>/dev/null || true
    fi

    info "Removing backups..."

    rm -rf "$BACKUP_DIR"

    info "Removing logs..."

    rm -rf "$LOG_DIR"

    info "Removing local Podman storage..."

    rm -rf "$PODMAN_DIR"

    success "Hermes installation data removed."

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
                 Portable Hermes Manager
============================================================

Installation:
  $BASE_DIR

Everything belonging to this Hermes installation:
  $BASE_DIR

------------------------------------------------------------
START / STOP
------------------------------------------------------------

  ./hermes.sh run
      Create and start Hermes

  ./hermes.sh start
      Start Hermes

  ./hermes.sh stop
      Stop Hermes

  ./hermes.sh restart
      Restart Hermes

------------------------------------------------------------
STATUS
------------------------------------------------------------

  ./hermes.sh status
      Show installation and container status

  ./hermes.sh health
      Check whether Hermes is actually responding

------------------------------------------------------------
LOGS
------------------------------------------------------------

  ./hermes.sh logs
      Follow live Hermes logs

  ./hermes.sh logs-last
      Show last 100 log lines

  ./hermes.sh logs-last 500
      Show last 500 log lines

  ./hermes.sh save-logs
      Save logs under ./logs/

------------------------------------------------------------
CONTAINER
------------------------------------------------------------

  ./hermes.sh shell
      Open shell inside Hermes

  ./hermes.sh exec <command>
      Execute command inside Hermes

  ./hermes.sh exec hermes "your prompt"
      Talk to the Hermes agent

  ./hermes.sh version
      Show Hermes version

------------------------------------------------------------
MAINTENANCE
------------------------------------------------------------

  ./hermes.sh update
      Pull latest Hermes image and recreate container

  ./hermes.sh backup
      Backup Hermes data

  ./hermes.sh restore <backup.tar.gz>
      Restore Hermes data

  ./hermes.sh disk
      Show disk usage

  ./hermes.sh prune
      Remove unused local Podman resources

  ./hermes.sh remove
      Remove container but keep data

  ./hermes.sh reset-data
      Delete Hermes data and recreate empty data directory

  ./hermes.sh destroy
      Delete ALL Hermes data, images and containers

------------------------------------------------------------
URL
------------------------------------------------------------

  http://localhost:${HERMES_PORT:-8642}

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
            run_hermes
            ;;

        start)
            start_container

            if container_running; then
                wait_for_hermes
            fi
            ;;

        stop)
            stop_hermes
            ;;

        restart)
            restart_hermes
            ;;

        status)
            status_hermes
            ;;

        health)
            health_hermes
            ;;

        logs)
            logs_hermes
            ;;

        logs-last)
            logs_last "${2:-100}"
            ;;

        save-logs)
            save_logs
            ;;

        shell)
            shell_hermes
            ;;

        exec)
            exec_hermes "$@"
            ;;

        version)
            version_hermes
            ;;

        update)
            update_hermes
            ;;

        backup)
            backup_hermes
            ;;

        restore)
            restore_hermes "${2:-}"
            ;;

        remove)
            remove_hermes
            ;;

        disk)
            disk_usage
            ;;

        prune)
            prune_hermes
            ;;

        reset-data)
            reset_data
            ;;

        destroy)
            destroy_hermes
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
