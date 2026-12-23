#!/bin/bash

#===========================================================================#
#                                                                           #
# Hestia Control Panel - ACME (RFC 8555) client library                     #
#                                                                           #
# Speaks ACME v2 with any certificate authority: endpoints are read from    #
# the CA directory, accounts are kept per CA, External Account Binding      #
# (EAB), ACME Renewal Information (ARI, RFC 9773) and preferred chains are  #
# supported. Needs curl, jq, openssl and perl.                              #
#                                                                           #
#===========================================================================#

ACME_CA_CONF="${ACME_CA_CONF:-$HESTIA/data/ssl/acme-ca.conf}"
ACME_CACHE_DIR="${ACME_CACHE_DIR:-$HESTIA/data/ssl/acme-cache}"
ACME_CA_KEYS="ID NAME DIRECTORY CAA EAB_REQUIRED EAB_KID EAB_HMAC_KEY CA_BUNDLE PREFERRED_CHAIN ENABLED DCV_NAME DCV_TYPE DCV_VALUE USERS USER_EAB DNS_PERSIST"
ACME_USER_AGENT="HestiaCP ACME client"

#----------------------------------------------------------#
#                     Encoding helpers                     #
#----------------------------------------------------------#

# base64url without padding (RFC 7515)
acme_b64url() {
	openssl base64 -A | tr '+/' '-_' | tr -d '='
}

# Decode base64url, with or without padding
acme_b64url_decode() {
	local s
	s=$(tr -- '-_' '+/' | tr -d '\r\n= ')
	case $((${#s} % 4)) in
		2) s="$s==" ;;
		3) s="$s=" ;;
	esac
	printf '%s' "$s" | openssl base64 -d -A
}

# Hex string to binary
acme_hex2bin() {
	perl -0777 -ne 's/[^0-9a-fA-F]//g; print pack("H*", $_)'
}

# Single quotes, double quotes, backslashes, backticks, dollar signs and
# line breaks are not allowed in values stored in the CA registry
acme_is_safe_value() {
	case "$1" in
		*"'"* | *'"'* | *'\'* | *'`'* | *'$'* | *$'\n'* | *$'\r'*) return 1 ;;
	esac
	return 0
}

# Read KEY='value' from a Hestia style line without eval
# Usage: acme_kv_get "$line" KEY
acme_kv_get() {
	local re="(^|[[:space:]])$2='([^']*)'"
	if [[ "$1" =~ $re ]]; then
		printf '%s' "${BASH_REMATCH[2]}"
	fi
}

#----------------------------------------------------------#
#                    CA registry                           #
#----------------------------------------------------------#

# Make sure the CA registry is only readable by root. The registry is created
# from $HESTIA/install/common/acme/acme-ca.conf by the installer and the
# 1.11.0 upgrade script.
acme_ca_init() {
	if [ ! -d "$(dirname "$ACME_CA_CONF")" ]; then
		mkdir -p "$(dirname "$ACME_CA_CONF")"
		chmod 750 "$(dirname "$ACME_CA_CONF")"
	fi
	if [ ! -e "$ACME_CA_CONF" ]; then
		(
			umask 077
			touch "$ACME_CA_CONF"
		)
	fi
	chmod 600 "$ACME_CA_CONF"
}

# CA id format: lowercase letters, digits, dot, dash and underscore
acme_is_ca_id_valid() {
	[[ "$1" =~ ^[a-z0-9][a-z0-9._-]{0,62}[a-z0-9]$ ]]
}

acme_ca_exists() {
	acme_ca_init
	acme_is_ca_id_valid "$1" || return 1
	grep -q "^ID='$1' " "$ACME_CA_CONF"
}

# List CA ids
acme_ca_ids() {
	acme_ca_init
	sed -n "s/^ID='\([^']*\)'.*/\1/p" "$ACME_CA_CONF"
}

# Load a CA into ACME_CA_* variables
acme_ca_load() {
	local line key
	acme_ca_exists "$1" || return 1
	line=$(grep -m1 "^ID='$1' " "$ACME_CA_CONF")
	for key in $ACME_CA_KEYS; do
		printf -v "ACME_CA_$key" '%s' "$(acme_kv_get "$line" "$key")"
	done
	ACME_CA_ENABLED="${ACME_CA_ENABLED:-yes}"
	ACME_CA_EAB_REQUIRED="${ACME_CA_EAB_REQUIRED:-no}"
	ACME_CA_DCV_TYPE="${ACME_CA_DCV_TYPE:-CNAME}"
	ACME_CA_USER_EAB="${ACME_CA_USER_EAB:-no}"
	ACME_CA_DNS_PERSIST="${ACME_CA_DNS_PERSIST:-no}"
	# Directory data belongs to the CA that was loaded before
	unset ACME_DIRECTORY_JSON
	return 0
}

# Write the ACME_CA_* variables back to the registry (adds the CA if new)
acme_ca_save() {
	local key value line="" tmp
	acme_ca_init
	for key in $ACME_CA_KEYS; do
		value="ACME_CA_$key"
		value="${!value}"
		if ! acme_is_safe_value "$value"; then
			echo "invalid characters in $key" >&2
			return 1
		fi
		line+="$key='$value' "
	done
	line="${line% }"
	tmp=$(mktemp "$ACME_CA_CONF.XXXXXX") || return 1
	ACME_LINE="$line" ACME_ID="ID='$ACME_CA_ID' " awk '
		BEGIN { l = ENVIRON["ACME_LINE"]; id = ENVIRON["ACME_ID"] }
		index($0, id) == 1 { print l; found = 1; next }
		{ print }
		END { if (!found) print l }
	' "$ACME_CA_CONF" > "$tmp" || {
		rm -f "$tmp"
		return 1
	}
	chmod 600 "$tmp"
	mv -f "$tmp" "$ACME_CA_CONF"
}

acme_ca_delete() {
	acme_ca_init
	sed -i "/^ID='$1' /d" "$ACME_CA_CONF"
}

# The CA used when none is given: ACME_DEFAULT_CA, or Let's Encrypt
acme_default_ca() {
	if [ -n "$ACME_DEFAULT_CA" ] && acme_ca_exists "$ACME_DEFAULT_CA"; then
		echo "$ACME_DEFAULT_CA"
	else
		echo 'letsencrypt'
	fi
}

# CA that Hestia 1.10 and older used: Let's Encrypt, or its staging
# environment on test servers (LE_STAGING, now ACME_DEFAULT_CA)
acme_legacy_ca() {
	if [ "$ACME_DEFAULT_CA" = 'letsencrypt-staging' ]; then
		echo 'letsencrypt-staging'
	else
		echo 'letsencrypt'
	fi
}

# First CA that is set: requested, stored on the domain, server default
acme_resolve_ca() {
	local ca
	for ca in "$@"; do
		if [ -n "$ca" ]; then
			echo "$ca"
			return
		fi
	done
	acme_default_ca
}

# CA of a domain: the stored ACME_CA, or for certificates issued before
# Hestia 1.11 (LETSENCRYPT=yes without ACME_CA) Let's Encrypt, the only CA
# those versions used. Otherwise the server default.
# Usage: acme_domain_ca STORED_CA LETSENCRYPT
acme_domain_ca() {
	if [ -n "$1" ]; then
		echo "$1"
	elif [ "$2" = 'yes' ]; then
		acme_legacy_ca
	else
		acme_default_ca
	fi
}

# Whether EAB credentials can be found for the loaded CA without asking
acme_ca_eab_ready() {
	[ "$ACME_CA_EAB_REQUIRED" != 'yes' ] && return 0
	[ -n "$ACME_CA_EAB_KID" ] && [ -n "$ACME_CA_EAB_HMAC_KEY" ] && return 0
	acme_is_zerossl && return 0
	return 1
}

# Whether a user may use the loaded CA: USERS is empty (every user) or a
# comma separated list that names the user
acme_ca_allowed() {
	[ -z "$ACME_CA_USERS" ] || [[ ",$ACME_CA_USERS," == *",$1,"* ]]
}

# Whether a user stored own EAB credentials for the loaded CA
acme_user_eab_configured() {
	[ -s "$(acme_account_dir "$1" "$ACME_CA_ID")/eab.conf" ]
}

# Whether a user can get certificates from the loaded CA: allowed, and EAB
# credentials of the server or of the user are available when needed
acme_ca_ready_for() {
	acme_ca_allowed "$1" || return 1
	acme_ca_eab_ready && return 0
	acme_user_eab_configured "$1"
}

# CA a user's certificates can be issued by: CA when it exists on this server
# and the user can use it, otherwise the server default. A restored backup can
# name a CA this server doesn't have, or one the user may not use here.
# Usage: acme_usable_ca USER CA
acme_usable_ca() {
	if (acme_ca_load "$2" && acme_ca_ready_for "$1"); then
		echo "$2"
	else
		acme_default_ca
	fi
}

# Tell a user and the admin in the panel that domains of the user moved to
# the server default CA, because their CA is not set up on this server or not
# available to the user, and what to do about it.
# Usage: acme_notify_ca_moved USER LIST (lines of "DOMAIN CA")
acme_notify_ca_moved() {
	local user=$1 domain ca items='' default_ca default_name
	default_ca=$(acme_default_ca)
	default_name=$(acme_ca_load "$default_ca" && echo "$ACME_CA_NAME")
	while read -r domain ca; do
		[ -n "$domain" ] || continue
		# Values from a backup: only show what looks like a CA id
		acme_is_ca_id_valid "$ca" || ca='unknown'
		if acme_ca_exists "$ca"; then
			items+="<li><code>$domain</code>: <code>$ca</code> is not available to $user (not in its allowed users, or no EAB credentials)</li>"
		else
			items+="<li><code>$domain</code>: <code>$ca</code> is not set up on this server</li>"
		fi
	done <<< "$2"
	[ -n "$items" ] || return 0

	if [ "$user" != "$ROOT_USER" ]; then
		"$BIN/v-add-user-notification" "$user" "SSL certificate authority not available" \
			"<p>The certificate authority of these domains is not available on this server. Their certificates are now issued by ${default_name:-$default_ca}:</p><ul>$items</ul><p>To keep using the old certificate authority, ask your administrator to add it, then select it again in the domain settings.</p>"
	fi
	"$BIN/v-add-user-notification" "$ROOT_USER" "SSL certificate authority missing ($user)" \
		"<p>Domains of <code>$user</code> moved to the default certificate authority, ${default_name:-$default_ca}:</p><ul>$items</ul><p>To move them back, add the certificate authority under Server Settings, SSL, ACME Certificate Authorities (or with <code>v-add-sys-acme-ca</code>), set its EAB credentials or allow the user, then select it again in the domain settings.</p>"
}

# Take a deleted user off the USERS list of every CA. A CA whose list would
# become empty (every user) is disabled and keeps no list instead.
acme_ca_remove_user() {
	local id users
	for id in $(acme_ca_ids); do
		acme_ca_load "$id" || continue
		[ -n "$ACME_CA_USERS" ] && acme_ca_allowed "$1" || continue
		users=",$ACME_CA_USERS,"
		users=${users//,$1,/,}
		users=${users#,}
		users=${users%,}
		if [ -z "$users" ]; then
			ACME_CA_ENABLED='no'
			# Nobody may use it until the admin picks new users
			users='-'
		fi
		ACME_CA_USERS=$users
		acme_ca_save
	done
}

acme_is_zerossl() {
	[[ "$ACME_CA_DIRECTORY" == https://acme.zerossl.com/* ]]
}

#----------------------------------------------------------#
#                     HTTP transport                       #
#----------------------------------------------------------#

# curl with the options shared by every ACME call. Certificates are always
# verified; a CA bundle can be set per CA for internal CAs.
acme_curl() {
	local args=(--silent --show-error --user-agent "$ACME_USER_AGENT"
		--connect-timeout 20 --max-time 120)
	if [ -n "$ACME_CA_CA_BUNDLE" ]; then
		args+=(--cacert "$ACME_CA_CA_BUNDLE")
	fi
	curl "${args[@]}" "$@"
}

# Last value of a response header
# Usage: acme_header "$headers" Name
acme_header() {
	printf '%s\n' "$1" | grep -i "^$2:" | tail -n1 | cut -d: -f2- \
		| sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' | tr -d '\r'
}

# Seconds from a Retry-After header (seconds or HTTP date), bounded
# Usage: acme_retry_after "$headers" DEFAULT [MAX]
acme_retry_after() {
	local value seconds max=${3:-60}
	value=$(acme_header "$1" 'Retry-After')
	if [[ "$value" =~ ^[0-9]+$ ]]; then
		seconds=$value
	elif [ -n "$value" ] && seconds=$(date -d "$value" +%s 2> /dev/null); then
		seconds=$((seconds - $(date +%s)))
	else
		seconds=$2
	fi
	[ "$seconds" -lt 1 ] && seconds=1
	[ "$seconds" -gt "$max" ] && seconds=$max
	echo "$seconds"
}

#----------------------------------------------------------#
#                       Directory                          #
#----------------------------------------------------------#

# Fetch the directory of the loaded CA, cached for a day
acme_directory_load() {
	local cache hash json
	if [ -n "$ACME_DIRECTORY_JSON" ]; then
		return 0
	fi
	if [ -z "$ACME_CA_DIRECTORY" ]; then
		ACME_ERROR="CA has no directory URL"
		return 1
	fi
	hash=$(printf '%s' "$ACME_CA_DIRECTORY" | openssl dgst -sha256 | awk '{print $NF}' | cut -c1-24)
	cache="$ACME_CACHE_DIR/directory-$hash.json"
	if [ -s "$cache" ] && [ -n "$(find "$cache" -mmin -1440 2> /dev/null)" ]; then
		json=$(cat "$cache")
	else
		if ! json=$(acme_curl --fail --retry 3 --retry-connrefused "$ACME_CA_DIRECTORY" 2>&1); then
			ACME_ERROR="unable to fetch ACME directory $ACME_CA_DIRECTORY: $json"
			return 1
		fi
	fi
	if ! printf '%s' "$json" | jq -e '.newNonce and .newAccount and .newOrder' > /dev/null 2>&1; then
		rm -f "$cache"
		ACME_ERROR="invalid ACME directory at $ACME_CA_DIRECTORY"
		return 1
	fi
	if [ ! -s "$cache" ] || [ -z "$(find "$cache" -mmin -1440 2> /dev/null)" ]; then
		mkdir -p "$ACME_CACHE_DIR" && chmod 700 "$ACME_CACHE_DIR"
		printf '%s\n' "$json" > "$cache"
	fi
	ACME_DIRECTORY_JSON=$json
	ACME_URL_NEW_NONCE=$(printf '%s' "$json" | jq -r '.newNonce // empty')
	ACME_URL_NEW_ACCOUNT=$(printf '%s' "$json" | jq -r '.newAccount // empty')
	ACME_URL_NEW_ORDER=$(printf '%s' "$json" | jq -r '.newOrder // empty')
	ACME_URL_RENEWAL_INFO=$(printf '%s' "$json" | jq -r '.renewalInfo // empty')
	ACME_TERMS=$(printf '%s' "$json" | jq -r '.meta.termsOfService // empty')
	if [ "$(printf '%s' "$json" | jq -r '.meta.externalAccountRequired // false')" = 'true' ]; then
		ACME_CA_EAB_REQUIRED='yes'
	fi
	return 0
}

#----------------------------------------------------------#
#                        Nonces / JWS                      #
#----------------------------------------------------------#

acme_nonce_fetch() {
	local headers
	acme_directory_load || return 1
	headers=$(acme_curl --head --retry 3 --retry-connrefused "$ACME_URL_NEW_NONCE" 2>&1)
	ACME_NONCE=$(acme_header "$headers" 'Replay-Nonce')
	if [ -z "$ACME_NONCE" ]; then
		ACME_ERROR="no nonce returned by $ACME_URL_NEW_NONCE"
		return 1
	fi
}

# Load an RSA account key and compute its JWK and thumbprint
# Usage: acme_key_load KEYFILE
acme_key_load() {
	local exponent modulus
	ACME_ACCOUNT_KEY=$1
	exponent=$(openssl rsa -in "$1" -noout -text 2> /dev/null | sed -n 's/^publicExponent: \([0-9]*\).*/\1/p')
	if [ -z "$exponent" ]; then
		ACME_ERROR="unable to read account key $1"
		return 1
	fi
	exponent=$(printf '%x' "$exponent")
	[ $((${#exponent} % 2)) -eq 1 ] && exponent="0$exponent"
	ACME_JWK_E=$(printf '%s' "$exponent" | acme_hex2bin | acme_b64url)
	modulus=$(openssl rsa -in "$1" -modulus -noout | sed -e 's/^Modulus=//')
	ACME_JWK_N=$(printf '%s' "$modulus" | acme_hex2bin | acme_b64url)
	# Members in lexicographic order, no whitespace (RFC 7638)
	ACME_JWK='{"e":"'"$ACME_JWK_E"'","kty":"RSA","n":"'"$ACME_JWK_N"'"}'
	ACME_THUMB=$(printf '%s' "$ACME_JWK" | openssl dgst -sha256 -binary | acme_b64url)
}

acme_key_generate() {
	(
		umask 077
		openssl genrsa -out "$1" 4096 > /dev/null 2>&1
	)
}

# Flattened JWS for a request
# Usage: acme_jws URL PAYLOAD (empty payload = POST-as-GET)
acme_jws() {
	local auth protected protected64 payload64 signature
	if [ -n "$ACME_KID" ]; then
		auth='"kid":"'"$ACME_KID"'"'
	else
		auth='"jwk":'"$ACME_JWK"
	fi
	protected='{"alg":"RS256",'"$auth"',"nonce":"'"$ACME_NONCE"'","url":"'"$1"'"}'
	protected64=$(printf '%s' "$protected" | acme_b64url)
	if [ -n "$2" ]; then
		payload64=$(printf '%s' "$2" | acme_b64url)
	else
		payload64=''
	fi
	signature=$(printf '%s' "$protected64.$payload64" \
		| openssl dgst -sha256 -binary -sign "$ACME_ACCOUNT_KEY" | acme_b64url)
	printf '{"protected":"%s","payload":"%s","signature":"%s"}' \
		"$protected64" "$payload64" "$signature"
}

# External Account Binding JWS (RFC 8555 7.3.4), signed with the CA's
# HMAC key over the account JWK
# Usage: acme_eab_jws EAB_KID EAB_HMAC_KEY
acme_eab_jws() {
	local protected64 payload64 hexkey signature
	protected64=$(printf '%s' '{"alg":"HS256","kid":"'"$1"'","url":"'"$ACME_URL_NEW_ACCOUNT"'"}' | acme_b64url)
	payload64=$(printf '%s' "$ACME_JWK" | acme_b64url)
	hexkey=$(printf '%s' "$2" | acme_b64url_decode | od -An -v -tx1 | tr -d ' \n')
	if [ -z "$hexkey" ]; then
		ACME_ERROR="invalid EAB HMAC key"
		return 1
	fi
	signature=$(printf '%s' "$protected64.$payload64" \
		| openssl dgst -sha256 -mac HMAC -macopt "hexkey:$hexkey" -binary | acme_b64url)
	printf '{"protected":"%s","payload":"%s","signature":"%s"}' \
		"$protected64" "$payload64" "$signature"
}

# Signed ACME request. Retries on badNonce.
# Sets ACME_STATUS, ACME_HEADERS, ACME_BODY (unless OUTPUT_FILE), ACME_LOCATION
# Usage: acme_request URL [PAYLOAD] [OUTPUT_FILE] [ACCEPT]
acme_request() {
	local url=$1 payload=$2 output=$3 accept=$4
	local attempt data header_file body_file
	local args=()
	header_file=$(mktemp) || return 1
	body_file=${output:-$(mktemp)}
	[ -n "$accept" ] && args+=(--header "Accept: $accept")
	ACME_STATUS=''
	ACME_ERROR=''
	for attempt in 1 2 3 4 5; do
		if [ -z "$ACME_NONCE" ]; then
			acme_nonce_fetch || break
		fi
		data=$(acme_jws "$url" "$payload") || break
		ACME_STATUS=$(acme_curl --request POST \
			--header "Content-Type: application/jose+json" "${args[@]}" \
			--data-binary "$data" --dump-header "$header_file" \
			--output "$body_file" --write-out '%{http_code}' "$url" 2> /dev/null)
		ACME_HEADERS=$(cat "$header_file")
		ACME_NONCE=$(acme_header "$ACME_HEADERS" 'Replay-Nonce')
		ACME_LOCATION=$(acme_header "$ACME_HEADERS" 'Location')
		if [ -z "$output" ]; then
			ACME_BODY=$(cat "$body_file")
		else
			ACME_BODY=''
		fi
		# Connection error: retry with a new nonce
		if [ -z "$ACME_STATUS" ] || [ "$ACME_STATUS" = '000' ]; then
			ACME_NONCE=''
			sleep $((attempt * 2))
			continue
		fi
		if [ "$ACME_STATUS" = '400' ] && [ -z "$output" ] \
			&& [ "$(printf '%s' "$ACME_BODY" | jq -r '.type // empty' 2> /dev/null)" = 'urn:ietf:params:acme:error:badNonce' ]; then
			continue
		fi
		if [ "$ACME_STATUS" = '503' ] && [ "$attempt" -lt 3 ]; then
			sleep "$(acme_retry_after "$ACME_HEADERS" 5 30)"
			continue
		fi
		break
	done
	rm -f "$header_file"
	[ -z "$output" ] && rm -f "$body_file"
	if [ -z "$ACME_STATUS" ] || [ "$ACME_STATUS" = '000' ]; then
		ACME_ERROR="${ACME_ERROR:-unable to connect to $url}"
		return 1
	fi
	return 0
}

# Human readable error from the last response
acme_error_detail() {
	local detail
	detail=$(printf '%s' "${1:-$ACME_BODY}" | jq -r '
		def p: ((.type // "") | sub("^urn:ietf:params:acme:error:"; "")) + ": " + (.detail // "");
		if type == "object" then
			if .error then .error | p
			elif .type then p + ([.subproblems[]? | " [" + ((.identifier.value // "") + "] " + p)] | join(""))
			else empty end
		else empty end' 2> /dev/null)
	echo "${detail:-HTTP status $ACME_STATUS}"
}

#----------------------------------------------------------#
#                        Accounts                          #
#----------------------------------------------------------#

acme_account_dir() {
	echo "$HESTIA/data/users/$1/ssl/acme/$2"
}

# Remove ACME accounts that are bound to the server wide EAB credentials of a
# CA from a copy of $USER_DATA/ssl, for a backup the user can download. With
# such an account key, certificates can be ordered on the server's (maybe
# paid) CA account outside of Hestia. A new account is registered after a
# restore. Accounts registered before EAB was stored in account.conf are
# removed when the CA has server wide EAB credentials and the user has none.
# Usage: acme_backup_strip_accounts SSL_DIR
acme_backup_strip_accounts() {
	local dir ca eab
	for dir in "$1"/acme/*/; do
		dir=${dir%/}
		[ -e "$dir/account.conf" ] || [ -e "$dir/account.key" ] || continue
		ca=$(basename "$dir")
		eab=''
		[ -e "$dir/account.conf" ] && eab=$(acme_kv_get "$(tr '\n' ' ' < "$dir/account.conf")" EAB)
		if [ -z "$eab" ] && [ ! -s "$dir/eab.conf" ] && (acme_ca_load "$ca" && [ -n "$ACME_CA_EAB_KID" ]); then
			eab=server
		fi
		if [ "$eab" = 'server' ]; then
			rm -f "$dir"/account.conf* "$dir"/account.key*
		fi
	done
	return 0
}

# Copy the Let's Encrypt account of Hestia 1.10 and older ($USER_DATA/ssl/le.conf
# and user.key) to the per CA layout, so existing users keep their account.
# The originals are left in place so a downgrade keeps working.
acme_account_migrate_legacy() {
	local user=$1 ssl_dir="$HESTIA/data/users/$1/ssl" ca dir line key
	[ -e "$ssl_dir/le.conf" ] && [ -e "$ssl_dir/user.key" ] || return 0
	acme_ca_init
	ca=$(acme_legacy_ca)
	dir=$(acme_account_dir "$user" "$ca")
	[ -e "$dir/account.conf" ] && return 0
	line=$(tr '\n' ' ' < "$ssl_dir/le.conf")
	[ -n "$(acme_kv_get "$line" KID)" ] || return 0
	mkdir -p "$dir"
	chmod 700 "$ssl_dir/acme" "$dir"
	cp -f "$ssl_dir/user.key" "$dir/account.key"
	chmod 600 "$dir/account.key"
	{
		for key in EMAIL KID THUMB; do
			echo "$key='$(acme_kv_get "$line" "$key")'"
		done
		echo "DIRECTORY='$(acme_kv_get "$(grep -m1 "^ID='$ca' " "$ACME_CA_CONF")" DIRECTORY)'"
	} > "$dir/account.conf"
	chmod 600 "$dir/account.conf"
}

# Load the account of a user at the loaded CA: sets ACME_KID, ACME_JWK, ACME_THUMB
# Returns 1 when there is no registered account
acme_account_load() {
	local dir conf
	dir=$(acme_account_dir "$1" "$ACME_CA_ID")
	[ -e "$dir/account.conf" ] && [ -e "$dir/account.key" ] || return 1
	conf=$(tr '\n' ' ' < "$dir/account.conf")
	# An account only exists at the directory it was registered with
	if [ -n "$(acme_kv_get "$conf" DIRECTORY)" ] \
		&& [ "$(acme_kv_get "$conf" DIRECTORY)" != "$ACME_CA_DIRECTORY" ]; then
		return 1
	fi
	ACME_KID=$(acme_kv_get "$conf" KID)
	ACME_ACCOUNT_EMAIL=$(acme_kv_get "$conf" EMAIL)
	[ -n "$ACME_KID" ] || return 1
	acme_key_load "$dir/account.key" || return 1
	# Key replaced after the account was registered
	if [ -n "$(acme_kv_get "$conf" THUMB)" ] && [ "$(acme_kv_get "$conf" THUMB)" != "$ACME_THUMB" ]; then
		return 1
	fi
	return 0
}

# Get EAB credentials from ZeroSSL for an email address
acme_zerossl_eab() {
	local answer
	if [ -z "$1" ]; then
		ACME_ERROR="ZeroSSL needs an email address to create EAB credentials"
		return 1
	fi
	answer=$(curl --silent --show-error --user-agent "$ACME_USER_AGENT" --max-time 60 \
		--data-urlencode "email=$1" 'https://api.zerossl.com/acme/eab-credentials-email' 2>&1)
	if [ "$(printf '%s' "$answer" | jq -r '.success // false' 2> /dev/null)" != 'true' ]; then
		ACME_ERROR="ZeroSSL EAB request failed: $answer"
		return 1
	fi
	ACME_EAB_KID=$(printf '%s' "$answer" | jq -r '.eab_kid')
	ACME_EAB_HMAC_KEY=$(printf '%s' "$answer" | jq -r '.eab_hmac_key')
}

# Register an account for a user at the loaded CA
# Usage: acme_account_register USER EMAIL [EAB_KID] [EAB_HMAC_KEY]
acme_account_register() {
	local user=$1 email=$2 dir payload eab contact=''
	dir=$(acme_account_dir "$user" "$ACME_CA_ID")
	acme_directory_load || return 1

	# Where the EAB credentials come from: user (own), server (the CA's server
	# wide ones), email (ZeroSSL, by e-mail address) or none. Stored with the
	# account: accounts bound with server credentials are left out of backups.
	local eab_source=none
	ACME_EAB_KID=${3:-}
	ACME_EAB_HMAC_KEY=${4:-}
	[ -n "$ACME_EAB_KID" ] && eab_source=user
	if [ -z "$ACME_EAB_KID" ] && [ -e "$dir/eab.conf" ]; then
		ACME_EAB_KID=$(acme_kv_get "$(tr '\n' ' ' < "$dir/eab.conf")" EAB_KID)
		ACME_EAB_HMAC_KEY=$(acme_kv_get "$(tr '\n' ' ' < "$dir/eab.conf")" EAB_HMAC_KEY)
		[ -n "$ACME_EAB_KID" ] && eab_source=user
	fi
	if [ -z "$ACME_EAB_KID" ] && [ -n "$ACME_CA_EAB_KID" ]; then
		ACME_EAB_KID=$ACME_CA_EAB_KID
		ACME_EAB_HMAC_KEY=$ACME_CA_EAB_HMAC_KEY
		eab_source=server
	fi
	if [ "$ACME_CA_EAB_REQUIRED" = 'yes' ] && [ -z "$ACME_EAB_KID" ]; then
		if acme_is_zerossl; then
			acme_zerossl_eab "$email" || return 1
			eab_source=email
		else
			ACME_ERROR="$ACME_CA_NAME requires External Account Binding: set EAB_KID and EAB_HMAC_KEY with v-change-sys-acme-ca"
			return 1
		fi
	fi

	mkdir -p "$dir"
	chmod 700 "$(dirname "$dir")" "$dir"
	if [ ! -e "$dir/account.key" ]; then
		acme_key_generate "$dir/account.key"
	fi
	acme_key_load "$dir/account.key" || return 1

	ACME_KID=''
	ACME_NONCE=''
	if [[ "$email" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]]; then
		contact=',"contact":["mailto:'"$email"'"]'
	fi
	if [ -n "$ACME_EAB_KID" ]; then
		eab=$(acme_eab_jws "$ACME_EAB_KID" "$ACME_EAB_HMAC_KEY") || return 1
		eab=',"externalAccountBinding":'"$eab"
	fi
	payload='{"termsOfServiceAgreed":true'"$contact$eab"'}'
	acme_request "$ACME_URL_NEW_ACCOUNT" "$payload" || return 1

	# Some CAs refuse contact addresses (for example at example.com)
	if [ "${ACME_STATUS:0:1}" != '2' ] && [ -n "$contact" ] \
		&& [[ "$(printf '%s' "$ACME_BODY" | jq -r '.type // empty' 2> /dev/null)" =~ (invalidContact|unsupportedContact) ]]; then
		payload='{"termsOfServiceAgreed":true'"$eab"'}'
		acme_request "$ACME_URL_NEW_ACCOUNT" "$payload" || return 1
		email=''
	fi
	if [ "${ACME_STATUS:0:1}" != '2' ] || [ -z "$ACME_LOCATION" ]; then
		ACME_ERROR="account registration at $ACME_CA_NAME failed: $(acme_error_detail)"
		return 1
	fi
	ACME_KID=$ACME_LOCATION
	ACME_ACCOUNT_EMAIL=$email
	{
		echo "EMAIL='$email'"
		echo "KID='$ACME_KID'"
		echo "THUMB='$ACME_THUMB'"
		echo "DIRECTORY='$ACME_CA_DIRECTORY'"
		echo "EAB='$eab_source'"
		echo "DATE='$(date +%F)'"
	} > "$dir/account.conf"
	chmod 600 "$dir/account.conf"
	return 0
}

#----------------------------------------------------------#
#                      Certificates                        #
#----------------------------------------------------------#

# Split a PEM chain: first certificate to CRT, the others to CA
# Usage: acme_split_chain PEM CRT CA
# Only the lines from BEGIN to END are copied: blank lines or text between the
# certificates are left out. Both files are emptied first, so nothing of an
# older certificate is left behind.
acme_split_chain() {
	: > "$2" && : > "$3" || return 1
	awk -v crt="$2" -v ca="$3" '
		/-----BEGIN CERTIFICATE-----/ { n++; in_cert = 1 }
		in_cert { if (n == 1) print > crt; else print > ca }
		/-----END CERTIFICATE-----/ { in_cert = 0 }
	' "$1" || return 1
	openssl x509 -in "$2" -noout 2> /dev/null
}

# Subject or issuer of a certificate, in one fixed form for comparing
# Usage: acme_cert_name subject|issuer FILE
acme_cert_name() {
	openssl x509 -in "$2" -noout "-$1" -nameopt RFC2253 2> /dev/null | sed "s/^$1=//"
}

# Fetch the issuer of a certificate from its "CA Issuers" URL (AIA, RFC 5280
# 4.2.2.1) as PEM, checked to be the issuer that signed it.
# Usage: acme_fetch_issuer CRT OUT
acme_fetch_issuer() {
	local crt=$1 out=$2 url raw
	url=$(openssl x509 -in "$crt" -noout -ext authorityInfoAccess 2> /dev/null \
		| sed -nE 's/^[[:space:]]*CA Issuers - URI:(https?:\/\/[^[:space:]]*).*/\1/p' | head -n1)
	[ -n "$url" ] || return 1
	raw=$(mktemp) || return 1
	if ! curl --silent --fail --location --max-time 30 --max-filesize 65536 \
		--user-agent "$ACME_USER_AGENT" --output "$raw" "$url"; then
		rm -f "$raw"
		return 1
	fi
	# DER (usual), PEM, or a PKCS#7 bundle
	openssl x509 -inform DER -in "$raw" -out "$out" 2> /dev/null \
		|| openssl x509 -in "$raw" -out "$out" 2> /dev/null \
		|| { openssl pkcs7 -inform DER -in "$raw" -print_certs 2> /dev/null | openssl x509 -out "$out" 2> /dev/null; }
	rm -f "$raw"
	[ -s "$out" ] || return 1
	# Must be the certificate that signed CRT
	[ "$(acme_cert_name subject "$out")" = "$(acme_cert_name issuer "$crt")" ] \
		&& openssl verify -no-CAfile -no-CApath -partial_chain -trusted "$out" "$crt" > /dev/null 2>&1
}

# Some CAs send a chain that misses an intermediate certificate, for example
# the leaf and a cross-signed root only. Add missing issuers from the AIA
# "CA Issuers" URL until the chain links up, at most 3, without roots.
# Usage: acme_complete_chain CRT CA
acme_complete_chain() {
	local crt=$1 ca=$2 cur=$1 next fetched added='' i dir
	dir=$(mktemp -d) || return 1
	for i in 1 2 3; do
		# Done when the first certificate of the chain sent by the CA signs cur
		next=$(acme_cert_name subject "$ca")
		if [ -n "$next" ] && [ "$next" = "$(acme_cert_name issuer "$cur")" ]; then
			break
		fi
		# A self-signed certificate (root) has no issuer to add
		if [ "$(acme_cert_name subject "$cur")" = "$(acme_cert_name issuer "$cur")" ]; then
			break
		fi
		fetched="$dir/issuer-$i.pem"
		acme_fetch_issuer "$cur" "$fetched" || break
		# Roots are not sent in a chain
		if [ "$(acme_cert_name subject "$fetched")" = "$(acme_cert_name issuer "$fetched")" ]; then
			break
		fi
		added+="$fetched "
		cur=$fetched
	done
	if [ -n "$added" ]; then
		# shellcheck disable=SC2086
		cat $added "$ca" > "$dir/chain.pem" && cat "$dir/chain.pem" > "$ca"
		ACME_CHAIN_ADDED=$(for f in $added; do acme_cert_name subject "$f"; done)
	fi
	rm -rf "$dir"
	return 0
}

# Issuer common name of the last certificate of a PEM chain
acme_chain_top_issuer() {
	awk '/-----BEGIN CERTIFICATE-----/ { buf = "" } { buf = buf $0 "\n" } END { printf "%s", buf }' "$1" \
		| openssl x509 -noout -issuer -nameopt RFC2253 2> /dev/null \
		| sed -n 's/.*CN=\(\([^,\\]\|\\.\)*\).*/\1/p' | sed 's/\\//g'
}

# Alternate chain URLs from Link headers
acme_alternate_links() {
	printf '%s\n' "$1" | grep -i '^link:' | tr ',' '\n' \
		| grep -i 'rel="\?alternate' | sed -n 's/.*<\([^>]*\)>.*/\1/p'
}

# ARI certificate identifier: base64url(AKI keyIdentifier).base64url(serial)
acme_ari_cert_id() {
	local aki serial
	aki=$(openssl x509 -in "$1" -noout -ext authorityKeyIdentifier 2> /dev/null \
		| sed -n '2,$p' | sed -e 's/^[[:space:]]*//' -e 's/^keyid://' | grep -m1 -E '^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2})+$')
	serial=$(openssl x509 -in "$1" -noout -serial 2> /dev/null | cut -d= -f2)
	[ -n "$aki" ] && [ -n "$serial" ] || return 1
	[ $((${#serial} % 2)) -eq 1 ] && serial="0$serial"
	# DER integers are signed: keep a leading zero byte when the high bit is set
	if [[ "${serial:0:1}" =~ [89A-Fa-f] ]]; then
		serial="00$serial"
	fi
	printf '%s.%s' "$(printf '%s' "$aki" | acme_hex2bin | acme_b64url)" \
		"$(printf '%s' "$serial" | acme_hex2bin | acme_b64url)"
}

# Seconds since the epoch of a date, nothing when the date is empty or can't
# be read. date -d "" is today 00:00, so empty input is checked first.
# Usage: acme_epoch DATE
acme_epoch() {
	[ -n "$1" ] || return 1
	date -d "$1" +%s 2> /dev/null
}

# Ask the CA when to renew a certificate (ARI, RFC 9773)
# Prints yes, no or unknown. Answers are cached until the CA's Retry-After.
acme_ari_should_renew() {
	local crt=$1 cert_id cache line now start end renew_at check_after headers body
	acme_directory_load > /dev/null 2>&1 || {
		echo unknown
		return
	}
	if [ -z "$ACME_URL_RENEWAL_INFO" ] || ! cert_id=$(acme_ari_cert_id "$crt"); then
		echo unknown
		return
	fi
	now=$(date +%s)
	cache="$ACME_CACHE_DIR/ari/$cert_id"
	if [ -e "$cache" ]; then
		line=$(tr '\n' ' ' < "$cache")
		check_after=$(acme_kv_get "$line" CHECK_AFTER)
		renew_at=$(acme_kv_get "$line" RENEW_AT)
	fi
	if [ -z "$renew_at" ] || [ "${check_after:-0}" -le "$now" ]; then
		headers=$(mktemp)
		body=$(acme_curl --fail --retry 2 --dump-header "$headers" "$ACME_URL_RENEWAL_INFO/$cert_id" 2> /dev/null)
		start=$(printf '%s' "$body" | jq -r '.suggestedWindow.start // empty' 2> /dev/null)
		end=$(printf '%s' "$body" | jq -r '.suggestedWindow.end // empty' 2> /dev/null)
		start=$(acme_epoch "$start")
		end=$(acme_epoch "$end")
		if [ -z "$start" ] || [ -z "$end" ] || [ "$end" -lt "$start" ]; then
			rm -f "$headers"
			if [ -n "$renew_at" ]; then
				[ "$renew_at" -le "$now" ] && echo yes || echo no
			else
				echo unknown
			fi
			return
		fi
		# Keep the chosen moment while the CA's window doesn't change
		if [ -z "$renew_at" ] || [ "$renew_at" -lt "$start" ] || [ "$renew_at" -gt "$end" ]; then
			renew_at=$((start + (RANDOM * 32768 + RANDOM) % (end - start + 1)))
		fi
		check_after=$((now + $(acme_retry_after "$(cat "$headers")" 21600 86400)))
		rm -f "$headers"
		mkdir -p "$ACME_CACHE_DIR/ari" && chmod 700 "$ACME_CACHE_DIR" "$ACME_CACHE_DIR/ari"
		echo "RENEW_AT='$renew_at' CHECK_AFTER='$check_after'" > "$cache"
	fi
	[ "$renew_at" -le "$now" ] && echo yes || echo no
}

# Fallback renewal rule: renew once less than a third of the lifetime is left
# Prints yes or no
acme_lifetime_should_renew() {
	local not_before not_after now lifetime
	not_before=$(acme_epoch "$(openssl x509 -in "$1" -noout -startdate 2> /dev/null | cut -d= -f2)")
	not_after=$(acme_epoch "$(openssl x509 -in "$1" -noout -enddate 2> /dev/null | cut -d= -f2)")
	if [ -z "$not_before" ] || [ -z "$not_after" ]; then
		echo yes
		return
	fi
	now=$(date +%s)
	lifetime=$((not_after - not_before))
	if [ $((not_after - now)) -lt $((lifetime / 3)) ]; then
		echo yes
	else
		echo no
	fi
}

# Whole days until a certificate expires, negative once it has expired.
# Prints nothing when the certificate can't be read.
acme_cert_days_left() {
	local not_after
	not_after=$(acme_epoch "$(openssl x509 -in "$1" -noout -enddate 2> /dev/null | cut -d= -f2)") || return 0
	[ -n "$not_after" ] || return 0
	echo $(((not_after - $(date +%s)) / 86400))
}

# Remove cached ARI data of a certificate (after it was replaced)
acme_ari_forget() {
	local cert_id
	cert_id=$(acme_ari_cert_id "$1") && rm -f "$ACME_CACHE_DIR/ari/$cert_id"
}

#----------------------------------------------------------#
#                       CAA records                        #
#----------------------------------------------------------#

# Make sure the CAA records of a zone hosted on this server allow the CA.
# Never removes records. Prints the ids of records it added.
# Usage: acme_caa_allow USER ZONE CAA_DOMAIN WILDCARD(yes/no)
acme_caa_allow() {
	local user=$1 zone=$2 caa=$3 wildcard=$4 records tag
	[ -n "$caa" ] || return 0
	[ -e "$HESTIA/data/users/$user/dns/$zone.conf" ] || return 0
	records=$("$BIN/v-list-dns-records" "$user" "$zone" json 2> /dev/null) || return 0
	for tag in issue issuewild; do
		local existing matching
		# CAA records at the zone apex with this tag
		existing=$(printf '%s' "$records" | jq -r --arg tag "$tag" --arg zone "$zone." '
			[.[] | select((.TYPE | ascii_upcase) == "CAA")
				| select(.RECORD == "@" or .RECORD == "" or .RECORD == $zone)
				| select(.VALUE | test("^[0-9]+\\s+" + $tag + "\\s"; "i"))] | length')
		matching=$(printf '%s' "$records" | jq -r --arg tag "$tag" --arg caa "$caa" --arg zone "$zone." '
			[.[] | select((.TYPE | ascii_upcase) == "CAA")
				| select(.RECORD == "@" or .RECORD == "" or .RECORD == $zone)
				| select(.VALUE | test("^[0-9]+\\s+" + $tag + "\\s"; "i"))
				| select(.VALUE | ascii_downcase | test("\"\\s*" + ($caa | ascii_downcase | gsub("\\."; "\\.")) + "\\s*[;\"]"))] | length')
		if [ "$tag" = 'issue' ]; then
			# No issue record means every CA may issue: add one, as Hestia always did
			[ "$matching" -gt 0 ] && continue
		else
			# issuewild only matters for wildcards, and only if the zone restricts them
			[ "$wildcard" = 'yes' ] && [ "$existing" -gt 0 ] && [ "$matching" -eq 0 ] || continue
		fi
		if "$BIN/v-add-dns-record" "$user" "$zone" '@' 'CAA' "0 $tag \"$caa\"" > /dev/null; then
			"$BIN/v-list-dns-records" "$user" "$zone" json 2> /dev/null | jq -r --arg v "0 $tag \"$caa\"" \
				'[.[] | select(.TYPE == "CAA" and .VALUE == $v) | .ID] | last // empty'
		fi
	done
}

#----------------------------------------------------------#
#              Domain pre-validation (DCV)                 #
#----------------------------------------------------------#

# Some CAs validate domains in advance, outside ACME: they check a DNS record
# with a value that belongs to the CA account (for example
# "_dnsauth CNAME <hash>.<ca domain>", or a TXT record at the zone apex) and
# then mark the ACME authorizations of the domain as valid. The record is set
# per CA with DCV_NAME ("@" for the apex), DCV_TYPE and DCV_VALUE.

# Whether the loaded CA uses a pre-validation record
acme_dcv_enabled() {
	[ -n "$ACME_CA_DCV_NAME" ] && [ -n "$ACME_CA_DCV_VALUE" ]
}

# The pre-validation record as it is added to a zone, for messages
acme_dcv_record() {
	echo "$ACME_CA_DCV_NAME $ACME_CA_DCV_TYPE $ACME_CA_DCV_VALUE"
}

# Check a pre-validation record value for a record type (CNAME or TXT). A
# CNAME value is checked without its trailing dot. Exits on an invalid value.
# Usage: acme_dcv_value_check TYPE VALUE
acme_dcv_value_check() {
	if [ "${1:-CNAME}" = 'CNAME' ]; then
		is_domain_format_valid "${2%.}" 'dcv_value'
	elif ! [[ "$2" =~ ^[[:alnum:]._:/+=-]{1,255}$ ]]; then
		check_result "$E_INVALID" "invalid DCV record value format :: $2"
	fi
}

# The pre-validation value a user set for own account at the loaded CA
# (v-change-acme-user-dcv), empty when none is set
# Usage: acme_user_dcv_value USER
acme_user_dcv_value() {
	local conf
	conf="$(acme_account_dir "$1" "$ACME_CA_ID")/dcv.conf"
	[ -s "$conf" ] || return 0
	acme_kv_get "$(tr '\n' ' ' < "$conf")" DCV_VALUE
}

# The value belongs to the CA account. A user with own EAB credentials has
# an own account, and the value the user set replaces the one of the CA.
# Usage: acme_dcv_load_user USER
acme_dcv_load_user() {
	local value
	acme_user_eab_configured "$1" || return 0
	value=$(acme_user_dcv_value "$1")
	[ -n "$value" ] || return 0
	ACME_CA_DCV_VALUE=$value
	ACME_CA_DCV_NAME=${ACME_CA_DCV_NAME:-_dnsauth}
	ACME_CA_DCV_TYPE=${ACME_CA_DCV_TYPE:-CNAME}
}

# DNS zone of the user that holds a domain: the domain itself or the
# closest parent zone hosted on this server
# Usage: acme_dns_zone USER DOMAIN
acme_dns_zone() {
	local zone=$2
	while [[ "$zone" == *.* ]]; do
		if [ -e "$HESTIA/data/users/$1/dns/$zone.conf" ]; then
			echo "$zone"
			return 0
		fi
		zone=${zone#*.}
	done
	return 1
}

# Add the pre-validation record of the loaded CA to the zone of a domain when
# the zone is hosted on this server. Records are never changed or removed:
# the CA checks the record again later.
# Prints: "added ZONE", "exists ZONE", "conflict ZONE VALUE" or "external"
# Usage: acme_dcv_ensure USER DOMAIN
acme_dcv_ensure() {
	local user=$1 zone records want have
	acme_dcv_enabled || return 0
	if [ -z "$DNS_SYSTEM" ] || ! zone=$(acme_dns_zone "$user" "$2"); then
		echo 'external'
		return 0
	fi
	want=$(printf '%s' "$ACME_CA_DCV_VALUE" | tr '[:upper:]' '[:lower:]')
	want=${want%.}
	records=$("$BIN/v-list-dns-records" "$user" "$zone" json 2> /dev/null) || {
		echo 'external'
		return 0
	}
	# Values of the records at the name: a CNAME can't share its name with
	# any other record, TXT records can (several TXT records at the apex)
	have=$(printf '%s' "$records" | jq -r --arg name "$ACME_CA_DCV_NAME" --arg zone "$zone" --arg type "$ACME_CA_DCV_TYPE" '
		[.[] | select((.RECORD | ascii_downcase) as $r
			| if $name == "@" then $r == "@" or $r == "" or $r == $zone or $r == ($zone + ".")
			else $r == $name or $r == ($name + "." + $zone) or $r == ($name + "." + $zone + ".") end)
			| select($type == "CNAME" or (.TYPE | ascii_upcase) == "TXT")
			| .VALUE | ascii_downcase | rtrimstr(".") | ltrimstr("\"") | rtrimstr("\"")] | .[]')
	if printf '%s\n' "$have" | grep -qxF -- "$want"; then
		echo "exists $zone"
	elif [ -z "$have" ] || [ "$ACME_CA_DCV_TYPE" = 'TXT' ]; then
		if "$BIN/v-add-dns-record" "$user" "$zone" "$ACME_CA_DCV_NAME" "$ACME_CA_DCV_TYPE" "$ACME_CA_DCV_VALUE" > /dev/null; then
			echo "added $zone"
		else
			echo "conflict $zone"
		fi
	else
		echo "conflict $zone $(printf '%s' "$have" | head -n1)"
	fi
}

#----------------------------------------------------------#
#              Persistent validation (dns-persist-01)      #
#----------------------------------------------------------#

# With dns-persist-01 (draft-ietf-acme-dns-persist) a CA checks a TXT record
# at _validation-persist.<domain> that names the CA and the ACME account. The
# record is published once and stays valid for later certificates. Hestia
# adds it to zones it hosts and never removes it. Set per CA with
# DNS_PERSIST=yes. The draft changed the record value between versions; the
# version is recognized from what the CA sends:
# - draft 04: challenge field issuerDomainNames, "accountdigest=sha-256/..."
# - drafts 02/03: directory meta.accountHashPrefix, "accounturi=<prefix>sha-256/..."
# - drafts 00/01: challenge field issuer-domain-names, "accounturi=<account URL>"

ACME_PERSIST_LABEL='_validation-persist'

# Whether the loaded CA uses persistent validation
acme_persist_enabled() {
	[ "$ACME_CA_DNS_PERSIST" = 'yes' ]
}

# Account digest of draft 02 to 04: SHA-256 of one length octet, the domain,
# the account key thumbprint and the account URL, unpadded base64url
# Usage: acme_persist_digest DOMAIN
acme_persist_digest() {
	{
		printf "\\$(printf '%03o' "${#1}")"
		printf '%s%s%s' "$1" "$ACME_THUMB" "$ACME_KID"
	} | openssl dgst -sha256 -binary | acme_b64url
}

# Issuer domain name to put in the record: one the challenge offers, the CAA
# domain of the CA when it is among them, otherwise the first
# Usage: acme_persist_issuer CHALLENGE_JSON
acme_persist_issuer() {
	local names name
	names=$(printf '%s' "$1" | jq -r '(.issuerDomainNames // .["issuer-domain-names"] // [])[]' 2> /dev/null)
	if [ -n "$ACME_CA_CAA" ] && printf '%s\n' "$names" | grep -qxF -- "$ACME_CA_CAA"; then
		name=$ACME_CA_CAA
	else
		name=$(printf '%s\n' "$names" | head -n1)
	fi
	# A DNS name: it goes into a DNS record
	[[ "$name" =~ ^[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?$ ]] || return 1
	echo "$name"
}

# TXT value for a domain at the loaded CA, with the loaded account
# (ACME_KID, ACME_THUMB) and directory
# Usage: acme_persist_value CHALLENGE_JSON DOMAIN WILDCARD(yes/no)
acme_persist_value() {
	local challenge=$1 domain=${2,,} wildcard=$3 issuer prefix value
	issuer=$(acme_persist_issuer "$challenge") || return 1
	prefix=$(printf '%s' "$ACME_DIRECTORY_JSON" | jq -r '.meta.accountHashPrefix // empty' 2> /dev/null)
	if [ -n "$prefix" ]; then
		value="$issuer; accounturi=${prefix}sha-256/$(acme_persist_digest "$domain")"
	elif printf '%s' "$challenge" | jq -e 'has("issuerDomainNames")' > /dev/null 2>&1; then
		value="$issuer; accountdigest=sha-256/$(acme_persist_digest "$domain")"
	else
		value="$issuer; accounturi=$ACME_KID"
	fi
	[ "$wildcard" = 'yes' ] && value+="; policy=wildcard"
	echo "$value"
}

# Values of the TXT records at a name, without quotes
# Usage: acme_txt_values USER ZONE RECORD
acme_txt_values() {
	"$BIN/v-list-dns-records" "$1" "$2" json 2> /dev/null | jq -r --arg name "$3" --arg zone "$2" '
		[.[] | select((.TYPE | ascii_upcase) == "TXT")
			| select((.RECORD | ascii_downcase) as $r | $r == $name or $r == ($name + "." + $zone) or $r == ($name + "." + $zone + "."))
			| .VALUE | gsub("\" *\""; "") | gsub("\""; "")] | .[]' 2> /dev/null
}

# Add the persistent validation record of a domain to its zone when the zone
# is hosted on this server. Existing records are never changed or removed.
# Prints: "added ZONE", "exists ZONE", "failed ZONE" or "external"
# Usage: acme_persist_ensure USER DOMAIN VALUE
acme_persist_ensure() {
	local user=$1 domain=${2,,} value=$3 zone name
	if [ -z "$DNS_SYSTEM" ] || ! zone=$(acme_dns_zone "$user" "$domain"); then
		echo 'external'
		return 0
	fi
	name=$ACME_PERSIST_LABEL
	[ "$domain" != "$zone" ] && name="$ACME_PERSIST_LABEL.${domain%."$zone"}"
	if acme_txt_values "$user" "$zone" "$name" | grep -qxF -- "$value"; then
		echo "exists $zone"
	elif "$BIN/v-add-dns-record" "$user" "$zone" "$name" 'TXT' "$value" > /dev/null; then
		echo "added $zone"
	else
		echo "failed $zone"
	fi
}

# Wait until our own DNS servers serve a TXT record, so the CA doesn't look
# before a DNS cluster is synced or bind has reloaded. Asks every
# authoritative nameserver of the zone, or the local DNS server when the zone
# has no NS records in public DNS (yet). Checks right away, then every second
# for the servers that still miss the record.
# Returns 1 after TIMEOUT seconds (default 90), with the servers that still
# miss the record in ACME_DNS_PENDING.
# Usage: acme_wait_dns_txt ZONE NAME VALUE [TIMEOUT]
acme_wait_dns_txt() {
	local zone=$1 name=$2 value=$3 timeout=${4:-90} servers ns deadline
	ACME_DNS_PENDING=''
	# Without dig nothing can be checked: give the DNS server a moment
	if ! command -v dig > /dev/null; then
		sleep 5
		return 0
	fi
	deadline=$((SECONDS + timeout))
	servers=$(dig +short +time=2 +tries=1 NS "$zone" 2> /dev/null | sed 's/\.$//' | grep -v '^;')
	[ -z "$servers" ] && servers='127.0.0.1'
	while :; do
		ACME_DNS_PENDING=''
		for ns in $servers; do
			if ! dig +short +norecurse +time=2 +tries=1 TXT "$name" "@$ns" 2> /dev/null \
				| sed -e 's/" *"//g' -e 's/"//g' | grep -qxF -- "$value"; then
				ACME_DNS_PENDING+="$ns "
			fi
		done
		[ -z "$ACME_DNS_PENDING" ] && return 0
		[ "$SECONDS" -ge "$deadline" ] && return 1
		servers=$ACME_DNS_PENDING
		sleep 1
	done
}

# Whether the persistent validation record of a domain can be seen in public
# DNS, for zones not hosted here
# Usage: acme_persist_published DOMAIN VALUE
acme_persist_published() {
	command -v dig > /dev/null || return 1
	dig +short +time=5 +tries=2 TXT "$ACME_PERSIST_LABEL.${1,,}" 2> /dev/null \
		| sed -e 's/" *"//g' -e 's/"//g' | grep -qxF -- "$2"
}
