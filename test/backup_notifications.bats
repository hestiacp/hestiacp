#!/usr/bin/env bats

# Runs v-backup-user against a disposable Hestia directory. The database
# clients, the remote storage and the mail wrapper are replaced.

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'

setup() {
	export HESTIA="$BATS_TEST_TMPDIR/hestia"
	export mails="$BATS_TEST_TMPDIR/mails"
	export storage="$BATS_TEST_TMPDIR/storage"
	export targets="$BATS_TEST_TMPDIR/targets"
	export backups="$BATS_TEST_TMPDIR/backup"
	export homes="$BATS_TEST_TMPDIR/home"
	queue="$HESTIA/data/queue/backup.pipe"
	account="$HESTIA/data/users/pilot"
	mocks="$BATS_TEST_TMPDIR/mocks.sh"
	mkdir -p "$HESTIA"/{bin,conf,data/queue,log,php/bin,web/inc} "$HESTIA/data/users/admin" "$account/ssl" \
		"$backups" "$storage" "$homes/pilot"
	ln -s "$BATS_TEST_DIRNAME/../func" "$HESTIA/func"
	ln -s "$BATS_TEST_DIRNAME/../bin/v-backup-user" "$HESTIA/bin/v-backup-user"
	ln -s "$(command -v /usr/local/hestia/php/bin/php || command -v php)" "$HESTIA/php/bin/php"
	printf '#!/bin/bash\nexit 0\n' > "$HESTIA/bin/v-log-action"
	cp "$HESTIA/bin/v-log-action" "$HESTIA/bin/v-add-user-notification"
	# Like the real wrapper: nothing is sent when the last argument is "no"
	printf '#!/bin/bash\n[ "$4" != no ] || exit 0\necho "$3: $(head -n 1)" >> "$mails"\n' > "$HESTIA/web/inc/mail-wrapper.php"
	chmod +x "$HESTIA"/bin/v-* "$HESTIA/web/inc/mail-wrapper.php"
	: > "$mails"
	: > "$HESTIA/log/error.log"

	echo "CONTACT='admin@example.com'" > "$HESTIA/data/users/admin/user.conf"
	printf "%s\n" "CONTACT='pilot@example.com'" "BACKUPS='2'" "U_BACKUPS='0'" "SUSPENDED='no'" > "$account/user.conf"
	: > "$account/backup.conf"
	printf '%s\n' "$HESTIA/bin/v-backup-user pilot yes" "$HESTIA/bin/v-backup-user other yes" > "$queue"
	for type in ftp b2 rclone; do
		printf "%s\n" "HOST='remote'" "USERNAME='u'" "PASSWORD='p'" "BPATH='/b'" "BUCKET='b'" "B2_KEYID='i'" "B2_KEY='k'" \
			> "$HESTIA/conf/$type.backup.conf"
	done
	echo "HOST='localhost' USER='root' PASSWORD='p' PORT='3306'" > "$HESTIA/conf/mysql.conf"
	echo "HOST='localhost' USER='postgres' PASSWORD='p' PORT='5432' TPL='template1'" > "$HESTIA/conf/pgsql.conf"
	use_backup_system local

	cat > "$mocks" <<'EOS'
# Skip the installed bootstrap file, and use the folders of the fixture.
source() {
	[ "$1" != /etc/hestiacp/hestia.conf ] || return 0
	builtin source "$@"
	if [ "$1" = "$HESTIA/func/main.sh" ]; then
		HOMEDIR="$homes"
		BACKUP="$backups"
	fi
}
chown() { :; }
df() { printf 'Filesystem Size Used Available Use%% Mounted\nfixture 100 1 99 1%% /\n'; }
stat() { if [ "$1" = -f ]; then echo '1024*1048576'; else command stat "$@"; fi; }
bc() { echo 1024; }
pgrep() { return 1; }
mariadb() { echo "Can't connect"; return 1; }
mysql() { mariadb; }
psql() { echo "Can't connect" >&2; return 1; }
runuser() { cat > /dev/null; [ -z "$broken_ftp" ] || echo 'Login failed.'; }
b2() { [ "$1 $2" != 'file upload' ] || upload "$4"; }
rclone() { [ "$1" != copy ] || { echo "$4" >> "$targets"; upload "$3"; }; }
upload() { [ -z "$broken_upload" ] && cp "$1" "$storage/"; }
EOS
}

use_backup_system() {
	printf "%s\n" "ROOT_USER='admin'" "BACKUP_SYSTEM='$1'" "BACKUP_MODE='gzip'" \
		"BACKUP_GZIP='1'" "BACKUP_LA_LIMIT='1000'" "BACKUP_DISK_LIMIT='95'" "DB_SYSTEM='mysql,pgsql'" \
		> "$HESTIA/conf/hestia.conf"
}

add_database() {
	echo "DB='pilot_db' DBUSER='pilot_db' HOST='localhost' TYPE='$1' SUSPENDED='no'" > "$account/db.conf"
}

# Without the notify argument, like the scheduled backups
run_backup() {
	run env BASH_ENV="$mocks" "$HESTIA/bin/v-backup-user" pilot
}

assert_one_mail() {
	run cat "$mails"
	assert_output "admin@example.com: $1"
}

assert_left_queue() {
	run cat "$queue"
	assert_output "$HESTIA/bin/v-backup-user other yes"
}

# The log shows that the backup ran in this folder
assert_no_temporary_files() {
	[ -s "$backups/pilot.log" ]
	run find "$backups" -mindepth 1 -type d
	assert_output ''
}

@test "A successful scheduled backup sends no email" {
	use_backup_system local,b2,rclone
	run_backup
	assert_success
	[ ! -s "$mails" ]
	[ ! -s "$HESTIA/log/error.log" ]
	[ "$(ls "$storage")" = "$(cd "$backups" && ls ./*.tar | cut -c 3-)" ]
	assert_left_queue
	assert_no_temporary_files
}

@test "An unreachable database server is reported once" {
	local type name
	for type in mysql pgsql; do
		name=MySQL port=3306
		[ "$type" = mysql ] || name=PostgreSQL port=5432
		echo "database type: $type"
		: > "$mails"
		add_database "$type"
		echo "$HESTIA/bin/v-backup-user pilot yes" >> "$queue"
		run_backup
		assert_failure
		assert_one_mail "Can't connect to $name localhost:$port"
		assert_left_queue
		assert_no_temporary_files
	done
}

@test "A failed FTP login is reported" {
	use_backup_system ftp
	broken_ftp=yes run_backup
	assert_failure
	assert_one_mail "Error: can't login to ftp ftp://u@remote"
	assert_left_queue
	assert_no_temporary_files
}

@test "A failed B2 or Rclone upload is reported" {
	local type
	for type in b2 rclone; do
		echo "backup system: $type"
		: > "$mails"
		: > "$HESTIA/log/error.log"
		use_backup_system "$type"
		echo "$HESTIA/bin/v-backup-user pilot yes" >> "$queue"
		broken_upload=yes run_backup
		assert_failure
		run cat "$mails"
		assert_output --partial "admin@example.com: Error: $type failed to upload pilot."
		[ "$(wc -l < "$mails")" -eq 1 ]
		[ "$(wc -l < "$HESTIA/log/error.log")" -eq 1 ]
		[ ! -s "$account/backup.conf" ]
		[ -z "$(ls "$backups"/*.tar 2> /dev/null)" ]
		assert_left_queue
		assert_no_temporary_files
	done
}

@test "A failed upload keeps and registers the local backup" {
	local type
	for type in b2 rclone; do
		echo "backup system: $type"
		: > "$mails"
		: > "$account/backup.conf"
		rm -f "$backups"/*.tar
		use_backup_system "local,$type"
		broken_upload=yes run_backup
		assert_success
		[ "$(wc -l < "$mails")" -eq 1 ]
		run cat "$account/backup.conf"
		assert_output --partial "BACKUP='$(cd "$backups" && ls ./*.tar | cut -c 3-)' TYPE='local'"
		assert_no_temporary_files
	done
}

@test "Rclone uploads to the top folder after a local backup was rotated" {
	use_backup_system local,rclone
	sed -i '/^BPATH=/d' "$HESTIA/conf/rclone.backup.conf"
	touch "$backups/pilot.2026-01-01_00-00-00.tar" "$backups/pilot.2026-01-02_00-00-00.tar"
	run_backup
	assert_success
	[ ! -e "$backups/pilot.2026-01-01_00-00-00.tar" ]
	run cat "$targets"
	assert_output 'remote:'
}
