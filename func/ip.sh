#!/bin/bash

#===========================================================================#
#                                                                           #
# Hestia Control Panel - IP/Network Function Library                        #
#                                                                           #
#===========================================================================#

# Global definitions
REGEX_IPV4="^((25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)(\.|$)){4}$"

# Check ip ownership
is_ip_owner() {
	owner=$(grep 'OWNER=' $HESTIA/data/ips/$ip | cut -f 2 -d \')
	if [ "$owner" != "$user" ]; then
		check_result "$E_FORBIDEN" "$ip is not owned by $user"
	fi
}

# Check if ip address is already registered in the system (any version)
is_ip_exists() {
	local check_ip="${1:-$ip}"
	[ -e "$HESTIA/data/ips/$check_ip" ]
}

# Check if ip address is free
is_ip_free() {
	local check_ip="${1:-$ip}"
	if [ -e "$HESTIA/data/ips/$check_ip" ]; then
		check_result "$E_EXISTS" "$check_ip is already exists"
	fi
}

# Check ip address specific value
is_ip_key_empty() {
	key="$1"
	string=$(cat $HESTIA/data/ips/$ip)
	eval $string
	eval value="$key"
	if [ -n "$value" ] && [ "$value" != '0' ]; then
		key="$(echo $key | sed -e "s/\$U_//")"
		check_result "$E_EXISTS" "IP is in use / $key = $value"
	fi
}

is_ip_rdns_valid() {
	local ip="$1"
	local network_ip=$(echo $ip | cut -d"." -f1-3)
	local awk_ip=$(echo $network_ip | sed 's|\.|/\&\&/|g')
	local rev_awk_ip=$(echo $awk_ip | rev)

	if [ -z "$rdns" ]; then
		local rdns=$(dig +short -x "$ip" | head -n 1 | sed 's/.$//') || unset rdns
	fi

	if [ -n "$rdns" ] && [ ! $(echo $rdns | awk "/$awk_ip/ || /$rev_awk_ip/") ]; then
		echo $rdns
		return 0 # True
	fi

	return 1 # False
}

# Update ip address value
update_ip_value() {
	key="$1"
	value="$2"
	conf="$HESTIA/data/ips/$ip"
	str=$(cat $conf)
	eval $str
	c_key=$(echo "${key//$/}")
	eval old="${key}"
	old=$(echo "$old" | sed -e 's/\\/\\\\/g' -e 's/&/\\&/g' -e 's/\//\\\//g')
	new=$(echo "$value" | sed -e 's/\\/\\\\/g' -e 's/&/\\&/g' -e 's/\//\\\//g')
	sed -i "$str_number s/$c_key='${old//\*/\\*}'/$c_key='${new//\*/\\*}'/g" \
		$conf
}

# New method that is improved on a later date we need to check if we can improve it for other locations
update_ip_value_new() {
	key="$1"
	value="$2"
	conf="$HESTIA/data/ips/$ip"
	check_ckey=$(grep "^$key='" $conf)
	if [ -z "$check_ckey" ]; then
		echo "$key='$value'" >> $conf
	else
		sed -i "s|^$key=.*|$key='$value'|g" $conf
	fi
}

# Get ip name
get_ip_alias() {
	ip_name=$(grep "NAME=" $HESTIA/data/ips/$local_ip | cut -f 2 -d \')
	if [ -n "$ip_name" ]; then
		echo "${1//./-}.$ip_name"
	fi
}

# Increase ip value
increase_ip_value() {
	sip=${1-ip}
	USER=${2-$user}
	web_key='U_WEB_DOMAINS'
	usr_key='U_SYS_USERS'
	current_web=$(grep "$web_key=" $HESTIA/data/ips/$sip | cut -f 2 -d \')
	current_usr=$(grep "$usr_key=" $HESTIA/data/ips/$sip | cut -f 2 -d \')
	if [ -z "$current_web" ]; then
		echo "Error: Parsing error"
		log_event "$E_PARSING" "$ARGUMENTS"
		exit "$E_PARSING"
	fi
	new_web=$((current_web + 1))
	if [ -z "$current_usr" ]; then
		new_usr="$USER"
	else
		check_usr=$(echo -e "${current_usr//,/\\n}" | grep -x "$USER")
		if [ -z "$check_usr" ]; then
			new_usr="$current_usr,$USER"
		else
			new_usr="$current_usr"
		fi
	fi

	# Make sure users list does not contain duplicates
	new_usr=$(echo "$new_usr" \
		| sed "s/,/\n/g" \
		| sort -u \
		| sed ':a;N;$!ba;s/\n/,/g')

	sed -i "s/$web_key='$current_web'/$web_key='$new_web'/g" \
		$HESTIA/data/ips/$sip
	sed -i "s/$usr_key='$current_usr'/$usr_key='$new_usr'/g" \
		$HESTIA/data/ips/$sip
}

# Decrease ip value
decrease_ip_value() {
	sip=${1-ip}
	local user=${2-$user}
	web_key='U_WEB_DOMAINS'
	usr_key='U_SYS_USERS'

	current_web=$(grep "$web_key=" $HESTIA/data/ips/$sip | cut -f 2 -d \')
	current_usr=$(grep "$usr_key=" $HESTIA/data/ips/$sip | cut -f 2 -d \')

	if [ -z "$current_web" ]; then
		check_result $E_PARSING "Parsing error"
	fi

	new_web=$((current_web - 1))
	# Match the complete address, 1.2.3.4 is also a part of 1.2.3.40
	check_ip=$(grep -c -F -e " IP='$sip'" -e " IP6='$sip'" $USER_DATA/web.conf)
	if [[ $check_ip = 0 ]]; then
		new_usr=$(echo "$current_usr" \
			| sed "s/,/\n/g" \
			| sed "s/^$user$//g" \
			| sed "/^$/d" \
			| sort -u \
			| sed ':a;N;$!ba;s/\n/,/g')
	else
		new_usr="$current_usr"
	fi

	sed -i "s/$web_key='$current_web'/$web_key='$new_web'/g" \
		$HESTIA/data/ips/$sip
	sed -i "s/$usr_key='$current_usr'/$usr_key='$new_usr'/g" \
		$HESTIA/data/ips/$sip
}

# Get ip address value
get_ip_value() {
	key="$1"
	string=$(cat $HESTIA/data/ips/$ip)
	eval $string
	eval value="$key"
	echo "$value"
}

# Get real ip address
get_real_ip() {
	set -- "${1//[[:space:]]/}"
	if [ -e "$HESTIA/data/ips/$1" ]; then
		echo "$1"
	else
		nat=$(grep -H "^NAT='$1'" $HESTIA/data/ips/* | head -n1)
		if [ -n "$nat" ]; then
			# sed on the literal ":NAT=" boundary (not a bare ":" cut) so IPv6
			# filenames, which themselves contain colons, aren't truncated.
			echo "$nat" | sed "s/:NAT=.*//" | xargs -I{} basename {} 2> /dev/null
		fi
	fi
}

# Convert CIDR to netmask
convert_cidr() {
	set -- $((5 - ($1 / 8))) 255 255 255 255 \
		$(((255 << (8 - ($1 % 8))) & 255)) 0 0 0
	if [[ $1 -gt 1 ]]; then
		shift $1
	else
		shift
	fi
	echo ${1-0}.${2-0}.${3-0}.${4-0}
}

# Convert netmask to CIDR
convert_netmask() {
	nbits=0
	IFS=.
	for dec in $1; do
		case $dec in
			255) let nbits+=8 ;;
			254) let nbits+=7 ;;
			252) let nbits+=6 ;;
			248) let nbits+=5 ;;
			240) let nbits+=4 ;;
			224) let nbits+=3 ;;
			192) let nbits+=2 ;;
			128) let nbits+=1 ;;
			0) ;;
		esac
	done
	echo "$nbits"
}

# Calculate broadcast address
get_broadcast() {
	OLD_IFS=$IFS
	IFS=.
	typeset -a I=($1)
	typeset -a N=($2)
	IFS=$OLD_IFS

	echo "$((${I[0]} | (255 ^ ${N[0]}))).$((${I[1]} | (255 ^ ${N[1]}))).$((${I[2]} | (255 ^ ${N[2]}))).$((${I[3]} | (255 ^ ${N[3]})))"
}

# Check if the given address is a private IPv4 address (RFC 1918, RFC 6598 shared
# address space or RFC 3927 link local)
is_private_ipv4() {
	[[ "$1" =~ ^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.|169\.254\.) ]]
}

# Move private IPv4 addresses without a NAT address to the end of the list, the
# first address is the default for new domains. Reads one address per line.
sort_private_ips_last() {
	local ip_name private=''
	while read -r ip_name; do
		if [ -z "$ip_name" ]; then
			continue
		elif is_private_ipv4 "$ip_name" && ! grep -q "^NAT='..*'" "$HESTIA/data/ips/$ip_name"; then
			private+="$ip_name"$'\n'
		else
			echo "$ip_name"
		fi
	done
	printf '%s' "$private"
}

# Get user ips, dedicated before shared
get_user_ips() {
	dedicated=$(grep -H "OWNER='$user'" $HESTIA/data/ips/*)
	dedicated=$(echo "$dedicated" | cut -f 1 -d : | sed 's=.*/==' | grep -E ${REGEX_IPV4})
	shared=$(grep -H -A1 "OWNER='$ROOT_USER'" $HESTIA/data/ips/* | grep shared)
	shared=$(echo "$shared" | cut -f 1 -d : | sed 's=.*/==' | cut -f 1 -d \- | grep -E ${REGEX_IPV4})
	for dedicated_ip in $dedicated; do
		shared=$(echo "$shared" | grep -v $dedicated_ip)
	done
	echo "$dedicated" | sort_private_ips_last
	echo "$shared" | sort_private_ips_last
}

# Get user ip
get_user_ip() {
	ip=$(get_user_ips | head -n1)
	if [ -z "$ip" ]; then
		check_result $E_NOTEXIST "no IP is available"
	fi
	local_ip=$ip
	nat=$(grep "^NAT" $HESTIA/data/ips/$ip | cut -f 2 -d \')
	if [ -n "$nat" ]; then
		ip=$nat
	fi
}

# Get user ip, skipped on IPv6-only servers (IPv6 but no IPv4 address available)
get_user_ip_if_available() {
	if [ -n "$(get_user_ips)" ] || [ -z "$(get_user_ip6s)" ]; then
		get_user_ip
	fi
}

# Validate ip address
is_ip_valid() {
	set -- "${1//[[:space:]]/}" "${@:2}"
	local_ip="$1"
	if [ ! -e "$HESTIA/data/ips/$1" ]; then
		nat=$(grep -H "^NAT='$1'" $HESTIA/data/ips/*)
		if [ -z "$nat" ]; then
			check_result "$E_NOTEXIST" "IP $1 doesn't exist"
		else
			nat=$(echo "$nat" | cut -f1 -d: | cut -f7 -d/)
			local_ip=$nat
		fi
	fi
	if [ -n "$2" ]; then
		if [ -z "$nat" ]; then
			ip_data=$(cat $HESTIA/data/ips/$1)
		else
			ip_data=$(cat $HESTIA/data/ips/$nat)
		fi
		ip_owner=$(echo "$ip_data" | grep OWNER= | cut -f2 -d \')
		ip_status=$(echo "$ip_data" | grep STATUS= | cut -f2 -d \')
		if [ "$ip_owner" != "$user" ] && [ "$ip_status" = 'dedicated' ]; then
			check_result "$E_FORBIDEN" "$user user can't use IP $1"
		fi
		get_user_owner
		if [ "$ip_owner" != "$user" ] && [ "$ip_owner" != "$owner" ]; then
			check_result "$E_FORBIDEN" "$user user can't use IP $1"
		fi
	fi
}

# === Websites on an IPv4 address (https://<IP>/) ===

# Print the public address of IP $1 (local or NAT address), if the IP is
# dedicated to user $2
get_dedicated_public_ip() (
	record="$HESTIA/data/ips/$(get_real_ip "$1")"
	[ -f "$record" ] || exit 1
	source_conf "$record"
	[ "$STATUS" = 'dedicated' ] && [ "$OWNER" = "$2" ] || exit 1
	echo "${NAT:-${record##*/}}"
)

# Print $1 as IPv4 address, if it is one. idn2 also turns other digits and dots
# into an address
get_ipv4_name() {
	local name="$1"
	[[ "$name" != *[![:ascii:]]* ]] || name=$(idn2 --quiet "$name")
	is_ipv4_name "$name" && echo "$name"
}

# An IPv4 address can only be the name of a website, or be in its certificate, if
# the website uses this address and it is dedicated to the user.
# $1 = names, separated by commas, $2 = IP of the website, $3 = user
check_ip_names() {
	local name names
	IFS=, read -r -a names <<< "$1"
	for name in "${names[@]}"; do
		[ -n "$(get_ipv4_name "$name")" ] || continue
		if [ "${PROXY_SYSTEM:-$WEB_SYSTEM}" != 'nginx' ]; then
			check_result "$E_DISABLED" "websites on an IP address need nginx"
		fi
		if [ "$name" != "$(get_dedicated_public_ip "$2" "$3")" ]; then
			check_result "$E_FORBIDEN" "$name is not the public address of a dedicated IP used by this website"
		fi
	done
}

# Check if alias $1 is an IPv4 address that is dedicated to another user than $2
is_foreign_ip_alias() (
	record="$HESTIA/data/ips/$(get_real_ip "$(get_ipv4_name "$1")")"
	[ -f "$record" ] || exit 1
	source_conf "$record"
	[ "$STATUS" = 'dedicated' ] && [ "$OWNER" != "$2" ]
)

# Refuse aliases $1, separated by commas, that are an IP address of another user
check_ip_aliases() {
	local name names
	IFS=, read -r -a names <<< "$1"
	for name in "${names[@]}"; do
		if is_foreign_ip_alias "$name" "$2"; then
			check_result "$E_FORBIDEN" "$name is a dedicated IP address of another user"
		fi
	done
}

# Remove them from $ALIAS when a website of user $1 is restored or gets a new owner
drop_ip_aliases() {
	local name names kept=''
	IFS=, read -r -a names <<< "$ALIAS"
	for name in "${names[@]}"; do
		if is_foreign_ip_alias "$name" "$1"; then
			echo "Removing alias $name, it is a dedicated IP address of another user"
		else
			kept+="${kept:+,}$name"
		fi
	done
	ALIAS="$kept"
}

# Print the public address of IP $1 and the path, without extension, of the
# certificate of the website with this address as name or alias, if there is one
get_ip_website() (
	source_conf "$HESTIA/data/ips/$1"
	public_ip="${NAT:-$1}"
	[ "$STATUS" = 'dedicated' ] || exit 1
	site=$(grep -m1 -E "^DOMAIN='${public_ip//./[.]}'| ALIAS='([^']*,)?${public_ip//./[.]}[,']" "$HESTIA/data/users/$OWNER/web.conf") || exit 1
	[[ "$site" =~ ^DOMAIN=\'([^\']*)\' ]] && domain="${BASH_REMATCH[1]}"
	[[ "$site" =~ \ IP=\'([^\']*)\' ]] && [ "$(get_real_ip "${BASH_REMATCH[1]}")" = "$1" ] || exit 1
	[[ "$site" != *" SSL='yes'"* ]] || cert="$HOMEDIR/$OWNER/conf/web/$domain/ssl/$domain"
	echo "$public_ip $cert"
)

# Check that the certificate in file $1 covers IP $2 and belongs to the key in
# the same file. The status is over 128 if openssl was killed, which
# is_web_domain_cert_valid does to every openssl process
is_ip_cert_valid() {
	local crt key
	crt=$(openssl x509 -in "$1" -noout -checkip "$2" -pubkey 2> /dev/null) || return $?
	key=$(openssl pkey -in "$1" -pubout 2> /dev/null) || return $?
	[[ "$crt" == *'does match'* && "$crt" == *"$key"* ]]
}

# Print listener config $1 with certificate $2, or with its own one if $2 is
# empty. The own lines are kept as comments. Only the default server is changed.
# Fails if a certificate line can't be replaced as a whole
set_ip_conf_cert() {
	awk -v dir="$HESTIA/ssl/ip/" -v pem="$2" '
		index($2, dir) == 1 {next}
		{
			sub(/^#ip-https#/, "")
			line[++n] = code = $0
			sub(/#.*/, "", code)
			if (code ~ /listen.*default_server/) is_default = 1
			if (code ~ /ssl_certificate(_key)?[ \t]/) {
				cert[n] = 1
				if (code !~ /^[ \t]*ssl_certificate(_key)?[ \t]+[^;]+;[ \t]*$/) mixed = 1
			}
			depth += gsub(/[{]/, "", code) - gsub(/[}]/, "", code)
			if (depth > 0) next

			if (pem != "" && is_default && mixed) exit 1
			for (i = 1; i <= n; i++) {
				if (pem != "" && is_default && cert[i]) {
					print "#ip-https#" line[i]
					split(line[i], word)
					line[i] = "\t" word[1] " " pem ";"
				}
				print line[i]
			}
			n = is_default = mixed = 0
			split("", cert)
		}
		END {if (n) exit 1}' "$1"
}

# Replace the content of a config in one step
replace_ip_conf() {
	cp -p "$1" "$1.new" && echo "$2" > "$1.new" && mv -f "$1.new" "$1"
}

# Clients send no server name for https://<IP>/, so nginx answers with the
# certificate of the default server in /etc/nginx/conf.d/<IP>.conf. Give it a
# copy of the certificate of the website on this address, or its own one back.
# All of it follows from the current user data: called before every restart, it
# also completes a change that failed or was interrupted.
update_ip_https() {
	local cert_dir="$HESTIA/ssl/ip" sites
	[ "${PROXY_SYSTEM:-$WEB_SYSTEM}" = 'nginx' ] || return 0
	# Only the few lines with an address as name or alias, this has to be fast
	sites=$(LC_ALL=C grep -hE "^DOMAIN='[0-9.]+'| ALIAS='([^']*,)?[0-9]+(\.[0-9]+){3}[,']" "$HESTIA"/data/users/*/web.conf)
	[ -n "$sites" ] || [ -d "$cert_dir" ] || return 0
	(
		flock -w 10 9 || exit 0
		declare -A old_conf new_conf
		ips=$(
			grep -lF "$cert_dir/" /etc/nginx/conf.d/*.conf | sed 's|.*/||; s|\.conf$||'
			grep -oE "^DOMAIN='[^']*'| ALIAS='[^']*'" <<< "$sites" | tr "'," '\n\n' \
				| while read -r name; do is_ipv4_name "$name" && get_real_ip "$name"; done
		)
		for ip in $(sort -u <<< "$ips"); do
			conf="/etc/nginx/conf.d/$ip.conf"
			[ -f "$conf" ] && [ -f "$HESTIA/data/ips/$ip" ] || continue
			public_ip='' cert='' pem=''
			read -r public_ip cert < <(get_ip_website "$ip")

			# The default site of Apache has the address as name and would win
			if [ -n "$public_ip" ] && [ "$WEB_SYSTEM" != 'nginx' ] && [ -f "/etc/$WEB_SYSTEM/conf.d/$ip.conf" ]; then
				sed -i "s/^\(\s*ServerName\s\+\)${ip//./[.]}\s*$/\1ip-default.invalid/" "/etc/$WEB_SYSTEM/conf.d/$ip.conf"
			fi

			if [ -n "$cert" ]; then
				pem="$cert_dir/$ip.pem"
				# With the address, to check the certificate again if that changes
				copy=$(echo "$public_ip" && cat "$cert.pem" <(echo) "$cert.key" 2> /dev/null)
				if [ "$copy" != "$(cat "$pem" 2> /dev/null)" ]; then
					mkdir -p "$cert_dir"
					(umask 077 && echo "$copy" > "$pem.new")
					is_ip_cert_valid "$pem.new" "$public_ip"
					case $? in
						0) mv -f "$pem.new" "$pem" ;;
						129 | 1[3-9]?) continue ;;
						*) pem='' ;;
					esac
				fi
			fi

			old=$(cat "$conf")
			new=$(set_ip_conf_cert "$conf" "$pem") && [ -n "$new" ] && [ "$new" != "$old" ] || continue
			old_conf[$conf]="$old"
			new_conf[$conf]="$new"
			replace_ip_conf "$conf" "$new"
		done

		# Undo what nginx refuses, the next call tries again. If it refuses the
		# old files too, the error is somewhere else
		if [ "${#new_conf[@]}" -gt 0 ] && ! nginx -t > /dev/null 2>&1; then
			for conf in "${!old_conf[@]}"; do replace_ip_conf "$conf" "${old_conf[$conf]}"; done
			nginx -t > /dev/null 2>&1 || new_conf=()
			for conf in "${!new_conf[@]}"; do
				replace_ip_conf "$conf" "${new_conf[$conf]}"
				nginx -t > /dev/null 2>&1 || replace_ip_conf "$conf" "${old_conf[$conf]}"
			done
		fi
		# Unused copies, also the .new files of a run that was killed
		for pem in "$cert_dir"/*; do
			grep -qF "$pem;" /etc/nginx/conf.d/*.conf || rm -f "$pem"
		done
		rmdir "$cert_dir" 2> /dev/null
	) 9< /etc/nginx/conf.d
}

# The server got another address: replace the whole address $1 by $2 in the
# websites of $user and rename the website named by it. If that fails, for
# example because the website is suspended, it keeps its name and files.
replace_website_ip() {
	local conf="$HESTIA/data/users/$user/web.conf" old="${1//./[.]}"
	local replace="s/\([^0-9A-Za-z.-]\)$old\([^0-9A-Za-z.-]\)/\1$2\2/"
	sed -i -e "/^DOMAIN='$old' /{${replace}2g;b}" -e "${replace}g" "$conf"
	if grep -qF "DOMAIN='$1' " "$conf"; then
		$BIN/v-change-web-domain-name "$user" "$1" "$2" no
	fi
}

# === IPv6 specific functions ===

# Check if the given address is an IPv6 address (IPv6 always contains ":")
is_ipv6_address() {
	[[ "$1" == *:* ]]
}

# Normalize an IPv6 address to its canonical compressed form (RFC 5952)
normalize_ipv6() {
	local normalized
	normalized=$($HESTIA_PHP -r '$ip = @inet_pton($argv[1]); echo ($ip === false) ? "" : inet_ntop($ip);' "$1" 2> /dev/null)
	echo "${normalized:-$1}"
}

# Get user ip6s
get_user_ip6s() {
	local ip_file ip_name ip_owner ip_status dedicated='' shared=''
	for ip_file in "$HESTIA"/data/ips/*:*; do
		[ -f "$ip_file" ] || continue
		ip_name="${ip_file##*/}"
		ip_owner=$(grep "^OWNER=" "$ip_file" | cut -f 2 -d \')
		ip_status=$(grep "^STATUS=" "$ip_file" | cut -f 2 -d \')
		if [ "$ip_owner" = "$user" ]; then
			dedicated="$dedicated $ip_name"
		elif [ "$ip_owner" = "$ROOT_USER" ] && [ "$ip_status" = 'shared' ]; then
			shared="$shared $ip_name"
		fi
	done
	for ip_name in $dedicated $shared; do
		echo "$ip_name"
	done
}

# Get user ipv6 (sets $ipv6 and $local_ipv6, empty if no IPv6 is available)
get_user_ipv6() {
	ipv6=$(get_user_ip6s | head -n1)
	local_ipv6="$ipv6"
}

# Validate ipv6 address
is_ipv6_valid() {
	local_ipv6="$1"
	if [ -z "$local_ipv6" ] || ! is_ipv6_address "$local_ipv6"; then
		check_result "$E_INVALID" "invalid IPv6 address :: $1"
	fi
	if [ ! -f "$HESTIA/data/ips/$1" ]; then
		check_result "$E_NOTEXIST" "IPv6 $1 doesn't exist"
	fi
	if [ -n "$2" ]; then
		ip_data=$(cat "$HESTIA/data/ips/$1")
		ip_owner=$(echo "$ip_data" | grep OWNER= | cut -f2 -d \')
		ip_status=$(echo "$ip_data" | grep STATUS= | cut -f2 -d \')
		if [ "$ip_owner" != "$user" ] && [ "$ip_status" = 'dedicated' ]; then
			check_result "$E_FORBIDEN" "$user user can't use IPv6 $1"
		fi
		get_user_owner
		if [ "$ip_owner" != "$user" ] && [ "$ip_owner" != "$owner" ]; then
			check_result "$E_FORBIDEN" "$user user can't use IPv6 $1"
		fi
	fi
}
