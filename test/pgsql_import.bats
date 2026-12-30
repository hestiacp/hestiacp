#!/usr/bin/env bats
#
# Unit tests for detecting SQL errors in PostgreSQL imports.
#
# These tests need no PostgreSQL server: psql is replaced by a stub that
# prints recorded error output.

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'

setup() {
	REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
	# shellcheck source=func/rebuild.sh
	source "${REPO_ROOT}/func/rebuild.sh"

	HESTIA="$(mktemp -d)"
	mkdir "$HESTIA/conf"
	echo "HOST='localhost'" > "$HESTIA/conf/pgsql.conf"
	touch "$HESTIA/dump.sql"
	parse_object_kv_list() { USER=postgres PASSWORD=x TPL=template1; }
	psql() {
		printf '%b' "$PSQL_ERRORS" >&2
		return "$PSQL_STATUS"
	}
	HOST=localhost
	DB=user_db
	PSQL_ERRORS=''
	PSQL_STATUS=0
}

teardown() {
	rm -rf "$HESTIA"
}

@test "PostgreSQL import: succeeds without errors" {
	run import_pgsql_database "$HESTIA/dump.sql"
	assert_success
}

@test "PostgreSQL import: fails when psql fails" {
	PSQL_STATUS=2
	run import_pgsql_database "$HESTIA/dump.sql"
	assert_failure
}

@test "PostgreSQL import: ignores DROP of missing objects" {
	PSQL_ERRORS='ERROR:  42P01: relation "public.u" does not exist\nLOCATION:  x\nSTATEMENT:  ALTER TABLE ONLY public.u DROP CONSTRAINT u_fkey;\nERROR:  42883: function public.f() does not exist\nSTATEMENT:  DROP FUNCTION public.f();\n'
	run import_pgsql_database "$HESTIA/dump.sql"
	assert_success
}

@test "PostgreSQL import: ignores notices and unknown SET parameters" {
	PSQL_ERRORS='NOTICE:  00000: skipping\nERROR:  42704: unrecognized configuration parameter\nSTATEMENT:  SET transaction_timeout = 0;\n'
	run import_pgsql_database "$HESTIA/dump.sql"
	assert_success
}

@test "PostgreSQL import: fails on an SQL error between ignored errors" {
	PSQL_ERRORS='ERROR:  42P01: no table\nSTATEMENT:  DROP TABLE a;\nERROR:  42P01: no table\nSTATEMENT:  INSERT INTO b VALUES (1);\nERROR:  42P01: no table\nSTATEMENT:  DROP TABLE c;\n'
	run import_pgsql_database "$HESTIA/dump.sql"
	assert_failure
}

@test "PostgreSQL import: fails on DROP refused for another reason" {
	PSQL_ERRORS='ERROR:  2BP01: other objects depend on it\nSTATEMENT:  DROP TABLE a;\n'
	run import_pgsql_database "$HESTIA/dump.sql"
	assert_failure
}

@test "PostgreSQL import: fails on translated errors and errors without statement" {
	PSQL_ERRORS='FEHLER:  22P04: zusaetzliche Daten\n'
	run import_pgsql_database "$HESTIA/dump.sql"
	assert_failure
}
