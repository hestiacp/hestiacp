#!/usr/bin/env bats

setup() {
	installer="${BATS_TEST_DIRNAME}/../install/hst-install-ubuntu.sh"
	workdir="$(mktemp -d)"
	sed -n '/^update_apt_repositories() {/,/^}$/p' "$installer" > "$workdir/update.sh"
	sed -n '/^update_apt_repositories$/,/^check_result .*apt-get update failed/p' "$installer" > "$workdir/update-call.sh"
	sed -n '/^# Installing apt packages$/,/^check_result .*apt-get install failed/p' "$installer" > "$workdir/install.sh"
	export workdir
}

teardown() {
	rm -rf "$workdir"
}

@test "repository update succeeds without retrying" {
	source "$workdir/update.sh"
	apt-get() { echo attempt >> "$workdir/attempts"; }
	sleep() { return 1; }

	run update_apt_repositories
	[ "$status" -eq 0 ]
	[ "$(wc -l < "$workdir/attempts")" -eq 1 ]
}

@test "repository update retries failed downloads without cached metadata" {
	source "$workdir/update.sh"
	apt-get() {
		printf '%s\n' "$*" >> "$workdir/attempts"
		[ "$(wc -l < "$workdir/attempts")" -ge 3 ]
	}
	sleep() { printf '%s\n' "$1" >> "$workdir/delays"; }

	run update_apt_repositories
	[ "$status" -eq 0 ]
	[ "$(wc -l < "$workdir/attempts")" -eq 3 ]
	[ "$(cat "$workdir/delays")" = $'15\n30' ]
	grep -Fx -- '-o Acquire::http::No-Cache=true -o Acquire::https::No-Cache=true -o APT::Update::Error-Mode=any -qq update' "$workdir/attempts"
}

@test "repository update stops after persistent failures" {
	source "$workdir/update.sh"
	apt-get() { echo attempt >> "$workdir/attempts"; return 100; }
	sleep() { :; }

	run update_apt_repositories
	[ "$status" -ne 0 ]
	[ "$(wc -l < "$workdir/attempts")" -eq 4 ]
}

@test "installer stops when the repository update fails" {
	update_apt_repositories() { return 1; }
	check_result() { [ "$1" -eq 0 ] || exit "$1"; }

	run source "$workdir/update-call.sh"
	[ "$status" -eq 1 ]
}

@test "package installation propagates its exit status" {
	apt-get() { return "$apt_status"; }
	check_result() { return "$1"; }
	sleep() { :; }
	software=example
	LOG="$workdir/install.log"
	spinner="/-\|"

	apt_status=0
	run source "$workdir/install.sh"
	[ "$status" -eq 0 ]

	apt_status=100
	run source "$workdir/install.sh"
	[ "$status" -eq 100 ]
}

@test "package installation retains standard input" {
	apt-get() { read -r answer && [ "$answer" = "response" ]; }
	check_result() { return "$1"; }
	software=example
	LOG="$workdir/install.log"

	run source "$workdir/install.sh" <<< "response"
	[ "$status" -eq 0 ]
}
