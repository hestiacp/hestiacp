#!/usr/bin/env bats

# Run real local archive/retention code against disposable data, without root.
setup() {
	HESTIA="${HESTIA:-$(cd "$BATS_TEST_DIRNAME/.." && pwd)}"
	workdir=$(mktemp -d)
	# bats has a variable called tmpdir too
	export BACKUP="$workdir/backup" ACCOUNT_FILES="$workdir/work"
	export user=pilot backup_new_date=2026-12-01_00-00-00 BACKUPS=1
	export BACKUP_DISK_LIMIT=95 E_BACKUP=21 E_EXISTS=4 E_DISK=13
	export BACKUP_SYSTEM=local,b2 B2_CALLS="$workdir/b2-calls"
	export OLD_BACKUP="$BACKUP/pilot.2026-11-30_00-00-00.tar"
	export NEW_BACKUP="$BACKUP/pilot.$backup_new_date.tar"
	mkdir -p "$BACKUP" "$ACCOUNT_FILES"
	printf 'new account data\n' > "$ACCOUNT_FILES/data"
	printf 'previous backup\n' > "$OLD_BACKUP"
	sed -n '/^local_backup_failed() {/,/^}$/p; /^local_backup() {/,/^}$/p' "$HESTIA/func/backup.sh" > "$workdir/backend.sh"
	sed -n '/^errorcode="0"/,/^# Calculation run time/{ /^# Calculation run time/d; p; }' \
		"$HESTIA/bin/v-backup-user" > "$workdir/dispatch.sh"
	export HESTIA="$workdir/hestia" SENDMAIL=send_mail MAILS="$workdir/mails"
	export QUEUE="$HESTIA/data/queue/backup.pipe"
	mkdir -p "$HESTIA/data/queue"
	printf 'v-backup-user pilot yes\nv-backup-user other yes\n' > "$QUEUE"
	cat > "$workdir/run.sh" <<'EOF'
tmpdir="$ACCOUNT_FILES"
log_event() { :; }
send_mail() { cat >> "$MAILS"; }
check_result() { [ "$1" -eq 0 ] || exit "$1"; }
df() { printf 'Filesystem Size Used Available Use%% Mounted\nfixture 100 1 99 %s%% /\n' "${DISK_PERCENT:-1}"; }
chown() { [ "${OWNER_MODE:-}" != fail ]; }
tar() {
	if [ "$1" = -cf ] && [ "${ARCHIVE_MODE:-}" = fail ]; then
		printf partial > "$2"
		return 2
	fi
	if [ "$1" = -cf ] && [ "${ARCHIVE_MODE:-}" = corrupt ]; then
		printf invalid > "$2"
		return 0
	fi
	command tar "$@"
}
b2_backup() { printf invoked > "$B2_CALLS"; }
source "$1/backend.sh"
source "$1/dispatch.sh"
printf 'REGISTER_TYPE=%s\n' "$BACKUP_SYSTEM"
EOF
}

teardown() { rm -rf "$workdir"; }

@test "tar failure preserves previous backup and prevents remote upload" {
	export ARCHIVE_MODE=fail
	run bash "$workdir/run.sh" "$workdir"
	[ "$status" -eq 21 ]
	[ "$(cat "$OLD_BACKUP")" = 'previous backup' ]
	[ ! -e "$NEW_BACKUP" ]
	[ ! -e "$B2_CALLS" ]
	[ ! -d "$ACCOUNT_FILES" ]
	[ "$(find "$BACKUP" -name '.pilot.*' | wc -l | tr -d ' ')" -eq 0 ]
	[[ "$output" == *'*** Local backup failed ***'* ]]
}

@test "failed backup is reported by email and leaves the queue" {
	export ARCHIVE_MODE=fail
	run bash "$workdir/run.sh" "$workdir"
	[ "$status" -eq 21 ]
	grep -q "Can't create local backup" "$MAILS"
	[ "$(cat "$QUEUE")" = 'v-backup-user other yes' ]
}

@test "unreadable archive preserves previous backup even if tar exits zero" {
	export ARCHIVE_MODE=corrupt
	run bash "$workdir/run.sh" "$workdir"
	[ "$status" -eq 21 ]
	[ -f "$OLD_BACKUP" ]
	[ ! -e "$NEW_BACKUP" ]
	[ ! -e "$B2_CALLS" ]
}

@test "ownership failure does not publish or rotate an archive" {
	export OWNER_MODE=fail
	run bash "$workdir/run.sh" "$workdir"
	[ "$status" -eq 21 ]
	[ -f "$OLD_BACKUP" ]
	[ ! -e "$NEW_BACKUP" ]
}

@test "capacity failure preserves previous archive and reports failure" {
	export DISK_PERCENT=99
	run bash "$workdir/run.sh" "$workdir"
	[ "$status" -eq 13 ]
	grep -q 'Not enough disk space' "$MAILS"
	[ "$(cat "$QUEUE")" = 'v-backup-user other yes' ]
	[ -f "$OLD_BACKUP" ]
	[ ! -e "$NEW_BACKUP" ]
	[ ! -e "$B2_CALLS" ]
}

@test "existing destination archive is never overwritten" {
	printf 'existing archive' > "$NEW_BACKUP"
	run bash "$workdir/run.sh" "$workdir"
	[ "$status" -eq 4 ]
	[ "$(cat "$NEW_BACKUP")" = 'existing archive' ]
	[ -f "$OLD_BACKUP" ]
}

@test "successful archive is readable before old archive is rotated" {
	run bash "$workdir/run.sh" "$workdir"
	[ "$status" -eq 0 ]
	[ ! -e "$OLD_BACKUP" ]
	[ -s "$NEW_BACKUP" ]
	[ "$(tar -xOf "$NEW_BACKUP" ./data)" = 'new account data' ]
	[ -e "$B2_CALLS" ]
	[ ! -d "$ACCOUNT_FILES" ]
}

@test "retention keeps the requested number of completed archives" {
	export BACKUPS=2
	older="$BACKUP/pilot.2026-11-29_00-00-00.tar"
	printf 'older backup' > "$older"
	run bash "$workdir/run.sh" "$workdir"
	[ "$status" -eq 0 ]
	[ ! -e "$older" ]
	[ -f "$OLD_BACKUP" ]
	[ -f "$NEW_BACKUP" ]
}
