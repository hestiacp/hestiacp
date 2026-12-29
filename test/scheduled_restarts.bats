#!/usr/bin/env bats

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'

setup() {
	export HESTIA="$BATS_TEST_TMPDIR/hestia"
	export restart_calls="$BATS_TEST_TMPDIR/restart-calls"
	restart_queue="$HESTIA/data/queue/restart.pipe"
	restart_mocks="$BATS_TEST_TMPDIR/restart-mocks.sh"
	mkdir -p "$HESTIA"/{bin,conf,data/queue,data/users/admin,log,web/inc}
	ln -s "$BATS_TEST_DIRNAME/../func" "$HESTIA/func"

	local script
	for script in v-restart-cron v-restart-dns v-restart-ftp v-restart-mail v-restart-proxy v-restart-service v-restart-web v-restart-web-backend; do
		ln -s "$BATS_TEST_DIRNAME/../bin/$script" "$HESTIA/bin/$script"
	done
	printf '#!/bin/bash\nexit 0\n' > "$HESTIA/bin/v-log-action"
	# A version that is not installed, so no real PHP-FPM pool is touched
	printf '#!/bin/bash\necho 0.0\n' > "$HESTIA/bin/v-list-sys-php"
	export sent_mails="$BATS_TEST_TMPDIR/sent-mails"
	: > "$sent_mails"
	printf '#!/bin/bash\ncat > /dev/null\necho "$2" >> "$sent_mails"\n' > "$HESTIA/web/inc/mail-wrapper.php"
	chmod +x "$HESTIA/bin/v-log-action" "$HESTIA/bin/v-list-sys-php" "$HESTIA/web/inc/mail-wrapper.php"
	echo "CONTACT='admin@example.com'" > "$HESTIA/data/users/admin/user.conf"

	cat > "$HESTIA/conf/hestia.conf" <<'EOF'
ROOT_USER='admin'
WEB_SYSTEM='nginx'
WEB_BACKEND='php-fpm'
PROXY_SYSTEM='nginx'
CRON_SYSTEM='cron'
FTP_SYSTEM='proftpd'
MAIL_SYSTEM='exim4'
IMAP_SYSTEM='dovecot'
DNS_SYSTEM='bind9'
DEBUG_MODE='false'
SCHEDULED_RESTART='no'
EOF
	cat > "$restart_mocks" <<'EOF'
# Redirect the installed bootstrap path into the fixture.
source() {
	if [ "$1" = /etc/hestiacp/hestia.conf ]; then
		builtin source "$HESTIA/conf/hestia.conf"
	else
		builtin source "$@"
	fi
}

service() {
	printf 'service %s\n' "$*" >> "$restart_calls"
	[ "$2" != configtest ] || [ -z "$broken_config" ]
}
/usr/sbin/named-checkconf() { [ -z "$broken_config" ]; }
nginx() { :; }
journalctl() { :; }
sleep() { :; }
systemctl() { printf 'systemctl %s\n' "$*" >> "$restart_calls"; }
EOF
	: > "$restart_queue"
	: > "$restart_calls"
}

# Start clean with the given SCHEDULED_RESTART value. The value is printed so a
# failing test shows which one it was running with.
use_scheduled_restart() {
	echo "SCHEDULED_RESTART='$1'"
	sed -i "s/^SCHEDULED_RESTART=.*/SCHEDULED_RESTART='$1'/" "$HESTIA/conf/hestia.conf"
	: > "$restart_queue"
	: > "$restart_calls"
	: > "$sent_mails"
}

run_queue() {
	run env BASH_ENV="$restart_mocks" bash "$restart_queue"
}

# Make every service restart fail
break_restarts() {
	rm "$HESTIA/bin/v-restart-service"
	printf '#!/bin/bash\nexit 20\n' > "$HESTIA/bin/v-restart-service"
	chmod +x "$HESTIA/bin/v-restart-service"
}

# Run a queued entry: the expected calls are made, and the entry is cleared
assert_queue_runs() {
	printf '%s now\n' "$HESTIA/bin/$1" > "$restart_queue"
	run_queue
	assert_success
	run cat "$restart_calls"
	assert_output "$2"
	[ ! -s "$restart_queue" ]
	[ ! -s "$sent_mails" ]
}

# Run a failing entry twice: one email, and nothing left to retry
assert_fails_once() {
	printf '%s now\n' "$HESTIA/bin/$1" > "$restart_queue"
	: > "$sent_mails"
	run_queue
	assert_failure
	run_queue
	assert_success
	[ ! -s "$restart_queue" ]
	run cat "$sent_mails"
	assert_output "$(hostname): $2 restart failed"
}

@test "Explicit service restart requests are always queued" {
	local value
	local script expected
	local -a jobs
	for value in no yes; do
		use_scheduled_restart "$value"
		jobs=()
		for script in v-restart-cron v-restart-dns v-restart-ftp v-restart-mail v-restart-proxy v-restart-web v-restart-web-backend; do
			run env BASH_ENV="$restart_mocks" "$HESTIA/bin/$script" scheduled
			assert_success
			jobs+=("$HESTIA/bin/$script now")
		done
		expected=$(printf '%s\n' "${jobs[@]}")
		run cat "$restart_queue"
		assert_output "$expected"
		[ ! -s "$restart_calls" ]
	done
}

@test "An omitted restart mode restarts immediately with automatic scheduling disabled" {
	use_scheduled_restart no

	run env BASH_ENV="$restart_mocks" "$HESTIA/bin/v-restart-web"
	assert_success
	run cat "$restart_calls"
	assert_output $'service nginx configtest\nsystemctl reload-or-restart nginx'
	[ ! -s "$restart_queue" ]
}

@test "An omitted restart mode queues with automatic scheduling enabled" {
	use_scheduled_restart yes

	run env BASH_ENV="$restart_mocks" "$HESTIA/bin/v-restart-web"
	assert_success
	run cat "$restart_queue"
	assert_output "$HESTIA/bin/v-restart-web now"
	[ ! -s "$restart_calls" ]
}

@test "An existing queued web restart runs and clears its entry" {
	local value
	for value in no yes; do
		use_scheduled_restart "$value"
		assert_queue_runs v-restart-web $'service nginx configtest\nsystemctl reset-failed nginx\nsystemctl restart nginx'
	done
}

@test "An existing queued mail restart restarts IMAP and SMTP and clears its entry" {
	local value
	for value in no yes; do
		use_scheduled_restart "$value"
		assert_queue_runs v-restart-mail $'systemctl reset-failed dovecot\nsystemctl restart dovecot\nsystemctl reset-failed exim4\nsystemctl restart exim4'
	done
}

@test "An existing queued dns restart runs and clears its entry" {
	local value
	for value in no yes; do
		use_scheduled_restart "$value"
		assert_queue_runs v-restart-dns $'systemctl reset-failed bind9\nsystemctl restart bind9'
	done
}

@test "A failed queued restart sends one email and is not retried" {
	local value
	break_restarts
	for value in no yes; do
		use_scheduled_restart "$value"
		assert_fails_once v-restart-mail dovecot
		assert_fails_once v-restart-dns bind9
		assert_fails_once v-restart-web nginx
		assert_fails_once v-restart-proxy nginx
		assert_fails_once v-restart-ftp proftpd
		assert_fails_once v-restart-cron cron
		assert_fails_once v-restart-web-backend php-fpm
	done
}

@test "A queued restart with a broken configuration sends one email and is not retried" {
	local value
	export broken_config=yes
	for value in no yes; do
		use_scheduled_restart "$value"
		assert_fails_once v-restart-dns bind9
		assert_fails_once v-restart-web nginx
		assert_fails_once v-restart-proxy nginx
	done
}

@test "Every new request that fails sends its own email" {
	local value
	break_restarts
	for value in no yes; do
		use_scheduled_restart "$value"
		assert_fails_once v-restart-mail dovecot
		assert_fails_once v-restart-mail dovecot
	done
}

@test "A failed background proxy restart sends an email" {
	local value
	break_restarts
	touch "$HESTIA/web/inc/nginx_proxy"
	for value in no yes; do
		use_scheduled_restart "$value"
		run env BASH_ENV="$restart_mocks" "$HESTIA/bin/v-restart-proxy" background
		assert_failure
		run cat "$sent_mails"
		assert_output "$(hostname): nginx restart failed"
	done
}

@test "A restart only clears its own queue entries" {
	local value
	for value in no yes; do
		use_scheduled_restart "$value"
		printf '%s\n' "$HESTIA/bin/v-restart-web now" "$HESTIA/bin/v-restart-web ssl" "$HESTIA/bin/v-restart-web-backend now" > "$restart_queue"
		run env BASH_ENV="$restart_mocks" "$HESTIA/bin/v-restart-web" yes
		assert_success
		run cat "$restart_queue"
		assert_output "$HESTIA/bin/v-restart-web-backend now"
	done
}
