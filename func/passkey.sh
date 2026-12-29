#!/bin/bash

#===========================================================================#
#                                                                           #
# Hestia Control Panel - Passkey (WebAuthn) Function Library                #
#                                                                           #
#===========================================================================#

# Passkeys of a user are stored in $HESTIA/data/users/USER/passkeys.conf, one
# line per passkey:
# ID='1' NAME='Laptop' CREDENTIAL_ID='...' USER_HANDLE='...' PUBLIC_KEY='...'
# SIGN_COUNT='0' RP_ID='panel.example.com' LAST_USED='' TIME='...' DATE='...'
# CREDENTIAL_ID and USER_HANDLE are base64url encoded, PUBLIC_KEY is the
# base64 encoded PEM public key.

# Maximum number of passkeys per user
PASSKEY_LIMIT=20

# Base64url validator: is_passkey_base64url_format_valid VALUE NAME MAX_LENGTH
is_passkey_base64url_format_valid() {
	if ! [[ "$1" =~ ^[A-Za-z0-9_-]+$ ]] || [ "${#1}" -gt "$3" ]; then
		check_result "$E_INVALID" "invalid $2 format"
	fi
}

# Relying party validator: is_passkey_rp_format_valid RP_ID ORIGIN
# The RP ID is the domain name the Control Panel is opened with, WebAuthn does
# not allow IP addresses. The origin must be https://RP_ID with optional port.
is_passkey_rp_format_valid() {
	local label='[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?'
	if [ "${#1}" -gt 253 ] || ! [[ "$1" =~ ^($label\.)*$label$ ]] \
		|| [[ "$1" =~ ^[0-9.]+$ ]]; then
		check_result "$E_INVALID" "invalid rp_id format :: $1"
	fi
	local port="${2#"https://$1:"}"
	if [ "$2" != "https://$1" ] \
		&& { [ "$2" != "https://$1:$port" ] || ! [[ "$port" =~ ^[1-9][0-9]{0,4}$ ]]; }; then
		check_result "$E_INVALID" "invalid origin format :: $2"
	fi
}

# Passkey name validator, the name is shown in the Control Panel and in JSON
# output, so quotes, backslashes and control characters are not allowed
is_passkey_name_format_valid() {
	local exclude="['\"\\\`\$<>|;&[:cntrl:]]"
	if [ -z "$1" ] || [ "${#1}" -gt 255 ] || [[ "$1" =~ $exclude ]]; then
		check_result "$E_INVALID" "invalid name format :: $1"
	fi
}

# Updates a value of a passkey: update_passkey_value CONF ID KEY VALUE
# VALUE must not contain quotes, slashes or ampersands
update_passkey_value() {
	sed -i "/^ID='$2' /s/ $3='[^']*'/ $3='$4'/" "$1"
}

# Prints the user that owns the passkey with the given credential id. Prints
# nothing if no user, or more than one user, has a passkey with this id.
get_passkey_owner() {
	local conf
	conf=$(grep -lF " CREDENTIAL_ID='$1' " "$HESTIA"/data/users/*/passkeys.conf 2> /dev/null)
	if [ -n "$conf" ] && [ "$(echo "$conf" | wc -l)" -eq 1 ]; then
		basename "$(dirname "$conf")"
	fi
}
