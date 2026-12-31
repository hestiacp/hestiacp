#!/usr/bin/env bats

# Let's Encrypt DNS validation through a DNS provider API (Cloudflare)
#
# Self contained: runs a local Cloudflare API mock (test/cloudflare-mock.py),
# creates its own users and domains and removes them again. No real token and
# no Let's Encrypt account are needed, so certificates are not issued here.

if [ "${PATH#*/usr/local/hestia/bin*}" = "$PATH" ]; then
	. /etc/profile.d/hestia.sh
fi

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'
load 'test_helper/bats-file/load'

function setup_file() {
	export CF_MOCK_PORT=18089
	export HESTIA_CF_API_BASE="http://127.0.0.1:$CF_MOCK_PORT/client/v4"
	export HESTIA_DNS_API_FALLBACK_WAIT=0
	export CF_TOKEN='hestiatest_0123456789abcdefghijklmn'
	export CF_ZONE='dnsapi-5301.test'
	python3 "$BATS_TEST_DIRNAME/cloudflare-mock.py" "$CF_MOCK_PORT" "$CF_TOKEN" "$CF_ZONE" \
		> /dev/null 2>&1 3>&- &
	echo $! > /tmp/hestia-cf-mock.pid
	for i in $(seq 1 50); do
		curl -s "http://127.0.0.1:$CF_MOCK_PORT/_records" > /dev/null && break
		sleep 0.1
	done
}

function teardown_file() {
	kill "$(cat /tmp/hestia-cf-mock.pid)" 2> /dev/null
	rm -f /tmp/hestia-cf-mock.pid
}

function setup() {
	HESTIA=/usr/local/hestia
	source $HESTIA/func/main.sh
	source $HESTIA/conf/hestia.conf
	user='test-5301'
	user2='test-5302'
	domain='dnsapi-5301.hestiacp.com'
	domain2='dnsapi-5302.hestiacp.com'
	admin="${ROOT_USER:-admin}"
}

# Records stored in the mock, as JSON
function mock_records() {
	curl -s "http://127.0.0.1:$CF_MOCK_PORT/_records" | jq '.result["zone-1"]'
}

@test "[ DNS API ] Setup: create users and web domains" {
	run v-add-user $user $user $user@hestiacp.com default "DNS API Test"
	assert_success
	run v-add-user $user2 $user2 $user2@hestiacp.com default "DNS API Test 2"
	assert_success
	run v-add-web-domain $user $domain
	assert_success
	run v-add-web-domain $user2 $domain2
	assert_success
}

@test "[ DNS API ] Unknown provider is refused" {
	run v-add-letsencrypt-dns-api $user route53 "$CF_TOKEN"
	assert_failure $E_INVALID
	assert_output --partial "invalid DNS API provider"
}

@test "[ DNS API ] Malformed token is refused" {
	run v-add-letsencrypt-dns-api $user cloudflare 'not a token;id'
	assert_failure $E_INVALID
	assert_output --partial "invalid API token format"
}

@test "[ DNS API ] Token refused by the API is not saved" {
	run v-add-letsencrypt-dns-api $user cloudflare 'wrongtoken_0123456789abcdefghijk'
	assert_failure $E_CONNECT
	assert_output --partial "Authentication error"
	assert_file_not_exist "$HESTIA/data/users/$user/dns-api.conf"
}

@test "[ DNS API ] Token read from stdin is saved for root only" {
	run bash -c "echo '$CF_TOKEN' | v-add-letsencrypt-dns-api $user cloudflare"
	assert_success
	refute_output

	assert_file_exist "$HESTIA/data/users/$user/dns-api.conf"
	run stat -c '%a %U %G' "$HESTIA/data/users/$user/dns-api.conf"
	assert_output "600 root root"
}

@test "[ DNS API ] List shows the scope but never the token" {
	run v-list-letsencrypt-dns-api $user json
	assert_success
	refute_output --partial "$CF_TOKEN"
	run jq -r '.[] | "\(.PROVIDER) \(.SCOPE) \(.CONFIGURED) \(.USER_TOKEN)"' <<< "$output"
	assert_output "cloudflare user yes yes"

	for format in shell plain csv; do
		run v-list-letsencrypt-dns-api $user $format
		assert_success
		refute_output --partial "$CF_TOKEN"
	done
}

@test "[ DNS API ] Token passed as argument is masked in the logs" {
	run v-add-letsencrypt-dns-api $user cloudflare "$CF_TOKEN"
	assert_success

	run grep -rF "$CF_TOKEN" /var/log/hestia/ "$HESTIA/data/users/$user/" --exclude=dns-api.conf
	assert_failure
	run grep -F "'$user' 'cloudflare' '******'" /var/log/hestia/system.log
	assert_success
}

@test "[ DNS API ] Server token: admins only by default" {
	run v-add-sys-letsencrypt-dns-api cloudflare "$CF_TOKEN"
	assert_success
	run stat -c '%a %U' "$HESTIA/conf/dns-api.conf"
	assert_output "600 root"

	v-change-sys-config-value LE_DNS_API_SHARED no

	run v-list-letsencrypt-dns-api $user2 json
	assert_success
	run jq -r '.[] | "\(.SCOPE)|\(.CONFIGURED)"' <<< "$output"
	assert_output "|no"

	if [ ! -f "$HESTIA/data/users/$admin/dns-api.conf" ]; then
		run v-list-letsencrypt-dns-api $admin json
		run jq -r '.[] | "\(.SCOPE)|\(.CONFIGURED)"' <<< "$output"
		assert_output "system|yes"
	fi

	run v-list-sys-letsencrypt-dns-api json
	assert_success
	refute_output --partial "$CF_TOKEN"
	run jq -r '"\(.PROVIDER) \(.CONFIGURED) \(.SHARED)"' <<< "$output"
	assert_output "cloudflare yes no"
}

@test "[ DNS API ] Server token shared with all users" {
	v-change-sys-config-value LE_DNS_API_SHARED yes
	run v-list-letsencrypt-dns-api $user2 json
	run jq -r '.[] | "\(.SCOPE)|\(.CONFIGURED)"' <<< "$output"
	assert_output "system|yes"

	# The user's own token takes precedence
	run v-list-letsencrypt-dns-api $user json
	run jq -r '.[] | "\(.SCOPE)|\(.CONFIGURED)"' <<< "$output"
	assert_output "user|yes"

	v-change-sys-config-value LE_DNS_API_SHARED no
}

@test "[ DNS API ] Helper: publish and remove a challenge record" {
	source $HESTIA/func/dns-api.sh
	DNS_API_PROVIDER=cloudflare
	DNS_API_TOKEN=$CF_TOKEN
	name="_acme-challenge.www.sub.$CF_ZONE"

	# A leftover of an interrupted run and a record of the user's own
	curl -s -X POST "http://127.0.0.1:$CF_MOCK_PORT/_records/zone-1" \
		-d "{\"type\":\"TXT\",\"name\":\"$name\",\"content\":\"old\",\"comment\":\"$DNS_API_RECORD_COMMENT\"}" > /dev/null
	curl -s -X POST "http://127.0.0.1:$CF_MOCK_PORT/_records/zone-1" \
		-d "{\"type\":\"TXT\",\"name\":\"$name\",\"content\":\"mine\"}" > /dev/null

	dns_api_add_challenge "$name" "challenge-value"
	assert_equal "$CF_ZONE_NAME" "$CF_ZONE"

	run jq -r '.[] | "\(.content) \(.ttl) \(.comment)"' <<< "$(mock_records)"
	assert_output --partial "mine null null"
	assert_output --partial "\"challenge-value\" 60 $DNS_API_RECORD_COMMENT"
	refute_output --partial "old"

	dns_api_cleanup
	run jq -r '.[].content' <<< "$(mock_records)"
	assert_output "mine"
	assert_equal "$DNS_API_RECORDS" ""
}

@test "[ DNS API ] Helper: names outside the token's zones fail clearly" {
	source $HESTIA/func/dns-api.sh
	DNS_API_PROVIDER=cloudflare
	DNS_API_TOKEN=$CF_TOKEN

	dns_api_add_challenge "_acme-challenge.example.org" "value" || status=$?
	assert_equal "$status" "1"
	assert_equal "$DNS_API_ERROR" "no Cloudflare zone found for example.org (check the token's zone permissions)"
}

@test "[ DNS API ] Helper: API errors are reported" {
	source $HESTIA/func/dns-api.sh
	DNS_API_PROVIDER=cloudflare
	DNS_API_TOKEN='wrongtoken_0123456789abcdefghijk'

	dns_api_add_challenge "_acme-challenge.$CF_ZONE" "value" || status=$?
	assert_equal "$status" "1"
	assert_equal "$DNS_API_ERROR" "Cloudflare API: 10000: Authentication error"
}

@test "[ Web ] Invalid challenge is refused" {
	run v-add-letsencrypt-domain $user $domain '' '' '' 'dns'
	assert_failure $E_INVALID
	assert_output --partial "invalid challenge format"
}

@test "[ Web ] DNS validation needs a usable token" {
	run v-add-letsencrypt-domain $user2 $domain2 '' '' '' cloudflare
	assert_failure $E_NOTEXIST
	assert_output --partial "No cloudflare API token available for user $user2"
}

@test "[ Web ] Domains without the key use the HTTP challenge" {
	run v-list-web-domain $user $domain json
	assert_success
	run jq -r '.[].LETSENCRYPT_CHALLENGE' <<< "$output"
	assert_output "http"
}

@test "[ Web ] Stored challenge is kept by restore and listed" {
	USER_DATA=$HESTIA/data/users/$user
	add_object_key 'web' 'DOMAIN' "$domain" 'LETSENCRYPT_CHALLENGE' 'FTP_USER'
	update_object_value 'web' 'DOMAIN' "$domain" '$LETSENCRYPT_CHALLENGE' 'cloudflare'

	run v-list-web-domain $user $domain json
	run jq -r '.[].LETSENCRYPT_CHALLENGE' <<< "$output"
	assert_output "cloudflare"

	run v-backup-user $user
	assert_success
	backup=$(ls -t /backup/$user.*.tar | head -n 1)

	# The token is never part of a backup
	run bash -c "tar -tf '$backup' | grep -F dns-api"
	assert_failure
	run bash -c "tar -xOf '$backup' | grep -aF '$CF_TOKEN'"
	assert_failure

	run v-delete-web-domain $user $domain yes
	assert_success
	run v-restore-user $user "$(basename "$backup")" "$domain" 'no' 'no' 'no' 'no' 'no'
	assert_success

	run v-list-web-domain $user $domain json
	run jq -r '.[].LETSENCRYPT_CHALLENGE' <<< "$output"
	assert_output "cloudflare"
}

# Create a web domain with a wildcard alias, go to a folder that holds a name
# matching it, and replace curl with a stub that logs the requests to Let's
# Encrypt and refuses the order, so nothing leaves this server
function setup_wildcard() {
	wild='wild-5301.hestiacp.com'
	USER_DATA=$HESTIA/data/users/$user
	if ! grep -qF "DOMAIN='$wild'" $USER_DATA/web.conf; then
		v-add-web-domain $user $wild '' no "www.$wild,*.$wild"
		openssl genrsa -out $USER_DATA/ssl/user.key 2048 2> /dev/null
		printf "KID='test'\nTHUMB='test'\n" > $USER_DATA/ssl/le.conf
	fi

	mkdir "$BATS_TEST_TMPDIR/bin" "$BATS_TEST_TMPDIR/web" "$BATS_TEST_TMPDIR/web/shop.$wild"
	cat > "$BATS_TEST_TMPDIR/bin/curl" <<- 'EOF'
		#!/bin/bash
		for arg in "$@"; do
			[[ "$arg" == '{"protected"'* ]] && echo "$arg" >> "$ACME_LOG"
		done
		status=200
		[[ "$*" == *new-order* ]] && status=400
		printf 'HTTP/2 %s \r\nreplay-nonce: test\r\n' "$status"
	EOF
	chmod +x "$BATS_TEST_TMPDIR/bin/curl"
	export ACME_LOG="$BATS_TEST_TMPDIR/acme.log"
	export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
	cd "$BATS_TEST_TMPDIR/web"
}

# Names in the logged certificate orders, sorted, one order per line
function ordered_names() {
	python3 -c '
import base64, json, sys
for line in open(sys.argv[1]):
    payload = json.loads(line)["payload"]
    order = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
    print(*sorted(i["value"] for i in order["identifiers"]))
' "$ACME_LOG"
}

@test "[ Web ] Wildcard alias is not expanded to folder names" {
	setup_wildcard

	run v-add-letsencrypt-domain $user $wild "*.$wild,www.$wild" '' '' cloudflare
	assert_failure $E_CONNECT
	assert_output --partial "new auth status 400"

	run v-add-letsencrypt-domain $user $wild "*.$wild" '' '' cloudflare
	assert_failure $E_CONNECT
	assert_output --partial "new auth status 400"

	run ordered_names
	assert_line --index 0 "*.$wild $wild www.$wild"
	assert_line --index 1 "*.$wild $wild"
}

@test "[ Web ] Renewal keeps the wildcard alias" {
	# The renewal script goes through all users: leave real certificates alone
	if grep -qs "LETSENCRYPT='yes'" $HESTIA/data/users/*/web.conf $HESTIA/data/users/*/mail.conf; then
		skip "Let's Encrypt is used on this server"
	fi
	setup_wildcard

	# Certificate that is due for renewal
	openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=$wild" \
		-addext "subjectAltName=DNS:*.$wild,DNS:$wild,DNS:www.$wild" \
		-keyout $USER_DATA/ssl/$wild.key -out $USER_DATA/ssl/$wild.crt 2> /dev/null
	add_object_key 'web' 'DOMAIN' "$wild" 'LETSENCRYPT_CHALLENGE' 'FTP_USER'
	update_object_value 'web' 'DOMAIN' "$wild" '$LETSENCRYPT_CHALLENGE' 'cloudflare'
	update_object_value 'web' 'DOMAIN' "$wild" '$LETSENCRYPT' 'yes'

	run v-update-letsencrypt-ssl
	assert_output --partial "new auth status 400"

	run ordered_names
	assert_output "*.$wild $wild www.$wild"
}

@test "[ DNS API ] Delete the user token" {
	run v-delete-letsencrypt-dns-api $user
	assert_success
	assert_file_not_exist "$HESTIA/data/users/$user/dns-api.conf"

	run v-list-letsencrypt-dns-api $user json
	run jq -r '.[].CONFIGURED' <<< "$output"
	assert_output "no"

	run v-delete-letsencrypt-dns-api $user
	assert_failure $E_NOTEXIST
}

@test "[ DNS API ] Delete the server token" {
	run v-delete-sys-letsencrypt-dns-api
	assert_success
	assert_file_not_exist "$HESTIA/conf/dns-api.conf"
}

@test "[ DNS API ] Cleanup: delete users" {
	run v-delete-user $user
	assert_success
	run v-delete-user $user2
	assert_success
	rm -f /backup/$user.*.tar
}
