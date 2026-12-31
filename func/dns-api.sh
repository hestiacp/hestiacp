#!/bin/bash

#===========================================================================#
#                                                                           #
# Hestia Control Panel - DNS API Function Library                           #
#                                                                           #
# Lets Let's Encrypt answer DNS-01 challenges at an external DNS provider,  #
# so certificates can be issued and renewed on servers that Let's Encrypt  #
# cannot reach over HTTP. Only Cloudflare is supported for now.             #
#                                                                           #
#===========================================================================#

# Comment set on the TXT records we create, so leftovers of an interrupted
# run can be told apart from records the user made
DNS_API_RECORD_COMMENT="Hestia ACME challenge"

# Cloudflare API endpoint (the variable is only meant for tests)
CF_API_BASE="${HESTIA_CF_API_BASE:-https://api.cloudflare.com/client/v4}"

# Records created during this run, as "ZONE_ID RECORD_ID" lines
DNS_API_RECORDS=''

# Last error message, for the caller
DNS_API_ERROR=''

# Path of the credentials file: dns_api_conf_path [USER]
# With a user: that user's credentials, without: the server's
dns_api_conf_path() {
	if [ -n "$1" ]; then
		echo "$HESTIA/data/users/$1/dns-api.conf"
	else
		echo "$HESTIA/conf/dns-api.conf"
	fi
}

# Check the provider name
is_dns_api_provider_valid() {
	if ! [[ "$1" =~ ^(cloudflare)$ ]]; then
		check_result "$E_INVALID" "invalid DNS API provider :: $1"
	fi
}

# Check the API token format without printing it
is_dns_api_token_format_valid() {
	if ! [[ "$1" =~ ^[A-Za-z0-9._-]{20,255}$ ]]; then
		check_result "$E_INVALID" "invalid API token format"
	fi
}

# Read the token from stdin when it was not passed as an argument
# (stdin keeps it out of the process list and shell history)
dns_api_read_token() {
	if [ -n "$token" ]; then
		return
	fi
	if [ ! -t 0 ]; then
		read -r token
	else
		read -r -s -p "API token: " token
		echo
	fi
}

# Read one value from a credentials file without sourcing it
dns_api_conf_value() {
	sed -n "s/^$2='\(.*\)'\$/\1/p" "$1" 2> /dev/null | head -n 1
}

# Store credentials: dns_api_write_conf USER|'' PROVIDER TOKEN
dns_api_write_conf() {
	local conf tmp
	conf=$(dns_api_conf_path "$1")
	tmp=$(umask 077 && mktemp "$conf.XXXXXX") || return 1
	printf "PROVIDER='%s'\nTOKEN='%s'\n" "$2" "$3" > "$tmp"
	chown root:root "$tmp"
	chmod 600 "$tmp"
	mv -f "$tmp" "$conf"
}

# May USER use the server's credentials?
# Admins always may; other users only when LE_DNS_API_SHARED is "yes", because
# the server token gives access to every zone in that Cloudflare account.
dns_api_system_allowed() {
	local role
	if [ "$LE_DNS_API_SHARED" = 'yes' ] || [ "$1" = "${ROOT_USER:-admin}" ]; then
		return 0
	fi
	role=$(dns_api_conf_value "$HESTIA/data/users/$1/user.conf" ROLE)
	[ "$role" = 'admin' ]
}

# Find the credentials for USER: the user's own first, then the server's.
# Sets DNS_API_PROVIDER, DNS_API_TOKEN and DNS_API_SCOPE (user|system).
dns_api_load() {
	local conf scope
	DNS_API_PROVIDER=''
	DNS_API_TOKEN=''
	DNS_API_SCOPE=''

	conf=$(dns_api_conf_path "$1")
	scope='user'
	if [ ! -f "$conf" ]; then
		conf=$(dns_api_conf_path)
		scope='system'
		if [ ! -f "$conf" ] || ! dns_api_system_allowed "$1"; then
			return 1
		fi
	fi

	DNS_API_PROVIDER=$(dns_api_conf_value "$conf" PROVIDER)
	DNS_API_TOKEN=$(dns_api_conf_value "$conf" TOKEN)
	DNS_API_SCOPE=$scope
	[ -n "$DNS_API_PROVIDER" ] && [ -n "$DNS_API_TOKEN" ]
}

#----------------------------------------------------------#
#                       Cloudflare                         #
#----------------------------------------------------------#

# Call the Cloudflare API: cf_api METHOD PATH [JSON]
# Stores the response body in CF_ANSWER (not printed, so callers need no
# subshell and keep DNS_API_ERROR). Returns 1 and sets DNS_API_ERROR on failure.
# The token goes to curl on stdin, not on the command line.
cf_api() {
	local args answer
	CF_ANSWER=''
	args=(--silent --show-error --max-time 30 --retry 2 --config -
		--user-agent "HestiaCP" --request "$1"
		--header "Content-Type: application/json")
	if [ -n "$3" ]; then
		args+=(--data "$3")
	fi
	answer=$(printf 'header = "Authorization: Bearer %s"\n' "$DNS_API_TOKEN" \
		| curl "${args[@]}" "$CF_API_BASE$2" 2>&1)
	if [ "$(echo "$answer" | jq -r '.success' 2> /dev/null)" != 'true' ]; then
		# Cloudflare puts the precise reason in error_chain (6003 -> "Invalid format for Authorization header")
		DNS_API_ERROR=$(echo "$answer" | jq -r '[.errors[]? | "\(.code): \(.message)" + ([.error_chain[]?.message] | if length > 0 then " (" + join(", ") + ")" else "" end)] | join(", ")' 2> /dev/null)
		if [ -z "$DNS_API_ERROR" ]; then
			DNS_API_ERROR=$(echo "$answer" | head -n 1 | cut -c 1-200)
		fi
		DNS_API_ERROR="Cloudflare API: ${DNS_API_ERROR:-no answer}"
		return 1
	fi
	CF_ANSWER=$answer
}

# Check that the token works and can read zones
cf_verify_token() {
	cf_api GET "/zones?per_page=1"
}

# Find the zone a name belongs to by walking up its labels.
# Sets CF_ZONE_ID, CF_ZONE_NAME and CF_ZONE_NS (name servers, one per line).
cf_find_zone() {
	local name=${1#\*.}
	CF_ZONE_ID=''
	CF_ZONE_NAME=''
	CF_ZONE_NS=''
	while [[ "$name" == *.* ]]; do
		cf_api GET "/zones?name=$name" || return 1
		CF_ZONE_ID=$(echo "$CF_ANSWER" | jq -r '.result[0].id // empty')
		if [ -n "$CF_ZONE_ID" ]; then
			CF_ZONE_NAME=$name
			CF_ZONE_NS=$(echo "$CF_ANSWER" | jq -r '.result[0].name_servers[]?')
			return 0
		fi
		name=${name#*.}
	done
	DNS_API_ERROR="no Cloudflare zone found for $1 (check the token's zone permissions)"
	return 1
}

# Delete TXT records at NAME left behind by an interrupted run.
# Only records carrying our comment are touched.
cf_delete_stale_txt() {
	local id ids
	cf_api GET "/zones/$1/dns_records?type=TXT&name=$2&per_page=100" || return 1
	ids=$(echo "$CF_ANSWER" | jq -r --arg c "$DNS_API_RECORD_COMMENT" '.result[] | select(.comment == $c) | .id')
	for id in $ids; do
		cf_api DELETE "/zones/$1/dns_records/$id" || return 1
	done
}

# Create a TXT record: cf_add_txt ZONE_ID NAME VALUE
# Sets CF_RECORD_ID
cf_add_txt() {
	local data
	CF_RECORD_ID=''
	data=$(jq -cn --arg name "$2" --arg content "\"$3\"" --arg comment "$DNS_API_RECORD_COMMENT" \
		'{type: "TXT", name: $name, content: $content, ttl: 60, comment: $comment}')
	cf_api POST "/zones/$1/dns_records" "$data" || return 1
	CF_RECORD_ID=$(echo "$CF_ANSWER" | jq -r '.result.id // empty')
}

# Wait until the zone's name servers answer with the new TXT value
# (Let's Encrypt asks them directly). Gives up after about two minutes.
# Without name servers, or when outgoing DNS is blocked, waits a fixed time.
dns_api_wait_txt() {
	local name=$1 value=$2 ns i answer answered found
	if [ -z "$CF_ZONE_NS" ] || ! command -v dig > /dev/null; then
		sleep "${HESTIA_DNS_API_FALLBACK_WAIT:-30}"
		return 0
	fi
	for ((i = 0; i < 24; i++)); do
		answered=0
		found=1
		for ns in $CF_ZONE_NS; do
			if answer=$(dig +short +time=3 +tries=1 TXT "$name" "@$ns" 2> /dev/null); then
				answered=1
				if ! echo "$answer" | tr -d '"' | grep -qxF "$value"; then
					found=0
				fi
			else
				found=0
			fi
		done
		if [ "$answered" -eq 0 ] && [ "$i" -eq 0 ]; then
			# No name server answered: outgoing DNS is probably blocked
			sleep "${HESTIA_DNS_API_FALLBACK_WAIT:-30}"
			return 0
		fi
		if [ "$found" -eq 1 ]; then
			return 0
		fi
		sleep 5
	done
	DNS_API_ERROR="TXT record $name not visible on the Cloudflare name servers after 2 minutes"
	return 1
}

#----------------------------------------------------------#
#            Provider-neutral challenge helpers            #
#----------------------------------------------------------#

# Check the loaded credentials against the provider
dns_api_verify() {
	case "$DNS_API_PROVIDER" in
		cloudflare) cf_verify_token ;;
		*)
			DNS_API_ERROR="unsupported DNS API provider $DNS_API_PROVIDER"
			return 1
			;;
	esac
}

# Publish a DNS-01 challenge: dns_api_add_challenge NAME VALUE
# NAME is the full record name (_acme-challenge.example.com)
dns_api_add_challenge() {
	case "$DNS_API_PROVIDER" in
		cloudflare)
			cf_find_zone "${1#_acme-challenge.}" || return 1
			cf_delete_stale_txt "$CF_ZONE_ID" "$1" || return 1
			cf_add_txt "$CF_ZONE_ID" "$1" "$2" || return 1
			DNS_API_RECORDS+="$CF_ZONE_ID $CF_RECORD_ID"$'\n'
			dns_api_wait_txt "$1" "$2"
			;;
		*)
			DNS_API_ERROR="unsupported DNS API provider $DNS_API_PROVIDER"
			return 1
			;;
	esac
}

# Remove every challenge record created during this run
dns_api_cleanup() {
	local zone_id record_id
	while read -r zone_id record_id; do
		if [ -n "$record_id" ] && [ "$DNS_API_PROVIDER" = 'cloudflare' ]; then
			cf_api DELETE "/zones/$zone_id/dns_records/$record_id"
		fi
	done <<< "$DNS_API_RECORDS"
	DNS_API_RECORDS=''
}
