#!/bin/bash

#===========================================================================#
#                                                                           #
# Hestia Control Panel - Domain Function Library                            #
#                                                                           #
#===========================================================================#

#----------------------------------------------------------#
#                   GENERAL FUNCTIONS                      #
#----------------------------------------------------------#

# Prepares a string for safe use in sed.
# Escapes backslashes, '|', and '&'.
sed_escape_replacement() {
	printf '%s' "$1" | sed -e 's/[\&|]/\\&/g'
}

#----------------------------------------------------------#
#                        WEB                               #
#----------------------------------------------------------#

# Web template check
is_web_template_valid() {
	if [ -n "$WEB_SYSTEM" ]; then
		tpl="$WEBTPL/$WEB_SYSTEM/$WEB_BACKEND/$1.tpl"
		stpl="$WEBTPL/$WEB_SYSTEM/$WEB_BACKEND/$1.stpl"
		if [ ! -e "$tpl" ] || [ ! -e "$stpl" ]; then
			check_result "$E_NOTEXIST" "$1 web template doesn't exist"
		fi
	fi
}

# Proxy template check
is_proxy_template_valid() {
	if [ -n "$PROXY_SYSTEM" ]; then
		tpl="$WEBTPL/$PROXY_SYSTEM/$1.tpl"
		stpl="$WEBTPL/$PROXY_SYSTEM/$1.stpl"
		if [ ! -e "$tpl" ] || [ ! -e "$stpl" ]; then
			check_result "$E_NOTEXIST" "$1 proxy template doesn't exist"
		fi
	fi
}

# Backend template check
is_backend_template_valid() {
	if [ -n "$WEB_BACKEND" ]; then
		if [ ! -e "$WEBTPL/$WEB_BACKEND/$1.tpl" ]; then
			check_result "$E_NOTEXIST" "$1 backend template doesn't exist"
		fi
	fi
}

# Web domain existence check
is_web_domain_new() {
	web=$(grep -F -H "DOMAIN='$1'" $HESTIA/data/users/*/web.conf)
	if [ -n "$web" ]; then
		if [ "$type" == 'web' ]; then
			check_result "$E_EXISTS" "Web domain $1 exists"
		fi
		web_user=$(echo "$web" | cut -f 7 -d /)
		if [ "$web_user" != "$user" ]; then
			check_result "$E_EXISTS" "Web domain $1 exists"
		fi
	fi
}

# Web alias existence check
is_web_alias_new() {
	grep -wH "$1" $HESTIA/data/users/*/web.conf | while read -r line; do
		user=$(echo $line | cut -f 7 -d /)
		string=$(echo $line | cut -f 2- -d ':')
		parse_object_kv_list $string
		if [ -n "$ALIAS" ]; then
			a1=$(echo "'$ALIAS'" | grep -F "'$1'")
			if [ -n "$a1" ] && [ "$2" == "web" ]; then
				return "$E_EXISTS"
			fi
			if [ -n "$a1" ] && [ "$user" != "$user" ]; then
				return "$E_EXISTS"
			fi
			a2=$(echo "'$ALIAS'" | grep -F "'$1,")
			if [ -n "$a2" ] && [ "$2" == "web" ]; then
				return "$E_EXISTS"
			fi
			if [ -n "$a2" ] && [ "$user" != "$user" ]; then
				return "$E_EXISTS"
			fi
			a3=$(echo "'$ALIAS'" | grep -F ",$1,")
			if [ -n "$a3" ] && [ "$2" == "web" ]; then
				return "$E_EXISTS"
			fi
			if [ -n "$a3" ] && [ "$user" != "$user" ]; then
				return "$E_EXISTS"
			fi
			a4=$(echo "'$ALIAS'" | grep -F ",$1'")
			if [ -n "$a4" ] && [ "$2" == "web" ]; then
				return "$E_EXISTS"
			fi
			if [ -n "$a4" ] && [ "$user" != "$user" ]; then
				return "$E_EXISTS"
			fi
		fi
	done
	if [ $? -ne 0 ]; then
		check_result "$E_EXISTS" "Web alias $1 exists"
	fi
}

# Prepare web backend
prepare_web_backend() {
	# Accept first function argument as backend template otherwise fallback to $template global variable
	local backend_template=${1:-$template}

	# Never keep the listener of a previously prepared domain
	backend_lsnr=''

	pool=$(find -L /etc/php/ -name "$domain.conf" -exec dirname {} \;)
	# Check if multiple-PHP installed
	regex="socket-(\d+)_(\d+)"
	if [[ $backend_template =~ ^.*PHP-([0-9])\_([0-9])$ ]]; then
		backend_version="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}"
		pool=$(find -L /etc/php/$backend_version -type d \( -name "pool.d" -o -name "*fpm.d" \))
	else
		backend_version=$(multiphp_default_version)
		if [ -z "$pool" ] || [ -z "$BACKEND" ]; then
			pool=$(find -L /etc/php/$backend_version -type d \( -name "pool.d" -o -name "*fpm.d" \))
		fi
	fi

	if [ ! -e "$pool" ]; then
		check_result $E_NOTEXIST "php-fpm pool doesn't exist"
	fi
	backend_type="$domain"
	if [ "$WEB_BACKEND_POOL" = 'user' ]; then
		backend_type="$user"
	fi
	if [ -e "$pool/$backend_type.conf" ]; then
		backend_lsnr=$(grep "listen =" $pool/$backend_type.conf)
		backend_lsnr=$(echo "$backend_lsnr" | cut -f 2 -d = | sed "s/ //")
		if [ -n "$(echo $backend_lsnr | grep /)" ]; then
			backend_lsnr="unix:$backend_lsnr"
		fi
	fi
}

# Delete web backend
delete_web_backend() {
	find -L /etc/php/ -type f -name "$backend_type.conf" -exec rm -f {} \;
}

# Prepare web aliases
prepare_web_aliases() {
	i=1
	for tmp_alias in ${1//,/ }; do
		tmp_alias_idn="$tmp_alias"
		if [[ "$tmp_alias" = *[![:ascii:]]* ]]; then
			tmp_alias_idn=$(idn2 --quiet $tmp_alias)
		fi
		if [[ $i -eq 1 ]]; then
			aliases="$tmp_alias"
			aliases_idn="$tmp_alias_idn"
			alias_string="ServerAlias $tmp_alias_idn"
		else
			aliases="$aliases,$tmp_alias"
			aliases_idn="$aliases_idn,$tmp_alias_idn"
			if (($i % 100 == 0)); then
				alias_string="$alias_string\n    ServerAlias $tmp_alias_idn"
			else
				alias_string="$alias_string $tmp_alias_idn"
			fi
		fi
		alias_number=$i
		((i++))
	done
}

# Update web domain values
prepare_web_domain_values() {
	if [[ "$domain" = *[![:ascii:]]* ]]; then
		domain_idn=$(idn2 --quiet $domain)
	else
		domain_idn=$domain
	fi
	group="$user"
	docroot="$HOMEDIR/$user/web/$domain/public_html"
	sdocroot="$docroot"
	if [ "$SSL_HOME" = 'single' ]; then
		sdocroot="$HOMEDIR/$user/web/$domain/public_shtml"
		$BIN/v-add-fs-directory "$user" "$HOMEDIR/$user/web/$domain/public_shtml"
		# Operate on the verified directory itself, the user owns the parent
		# directory and could replace public_shtml with a symlink
		(cd_user_dir "$user" "web/$domain/public_shtml" && chmod 751 . && chown "www-data:$user" .)
	fi

	if [ -n "$WEB_BACKEND" ]; then
		prepare_web_backend "$BACKEND"
	fi

	server_alias=''
	alias_string=''
	aliases_idn=''
	ssl_ca_str=''
	prepare_web_aliases $ALIAS

	ssl_crt="$HOMEDIR/$user/conf/web/$domain/ssl/$domain.crt"
	ssl_key="$HOMEDIR/$user/conf/web/$domain/ssl/$domain.key"
	ssl_pem="$HOMEDIR/$user/conf/web/$domain/ssl/$domain.pem"
	ssl_ca="$HOMEDIR/$user/conf/web/$domain/ssl/$domain.ca"
	if [ ! -e "$USER_DATA/ssl/$domain.ca" ]; then
		ssl_ca_str='#'
	fi

	# Set correct document root
	if [ -n "$CUSTOM_DOCROOT" ]; then
		# Custom document root has been set by the user, import from configuration
		custom_docroot="$CUSTOM_DOCROOT"
		docroot="$custom_docroot"
		sdocroot="$docroot"
	elif [ -n "$CUSTOM_DOCROOT" ] && [ -n "$target_directory" ]; then
		# Custom document root has been specified with a different target than public_html
		if [ -d "$HOMEDIR/$user/web/$target_domain/public_html/$target_directory/" ]; then
			custom_docroot="$HOMEDIR/$user/web/$target_domain/public_html/$target_directory"
			docroot="$custom_docroot"
			sdocroot="$docroot"
		fi
	elif [ -n "$CUSTOM_DOCROOT" ] && [ -z "$target_directory" ]; then
		# Set custom document root to target domain's public_html folder
		custom_docroot="$HOMEDIR/$user/web/$target_domain/public_html"
		docroot="$custom_docroot"
		sdocroot="$docroot"
	else
		# No custom document root specified, use default
		docroot="$HOMEDIR/$user/web/$domain/public_html"
		sdocroot="$docroot"
	fi

	if [ "$SUSPENDED" = 'yes' ]; then
		docroot="$HESTIA/data/templates/web/suspend"
		sdocroot="$HESTIA/data/templates/web/suspend"
		if [ "$PROXY_SYSTEM" == "nginx" ]; then
			PROXY="suspended"
		else
			TPL="suspended"
		fi
	fi
}

# Prepare the addresses used for template substitution
#   $local_ip  - IPv4 address of the domain (may be empty for IPv6-only domains)
#   $1         - IPv6 address of the domain (may be empty)
# Sets:
#   tpl_ip     - value of %ip% (IPv4 address, or [IPv6] for IPv6-only domains)
#   tpl_ipv6   - additional IPv6 address for dual-stack listen directives
prepare_web_ip_values() {
	tpl_ip="$local_ip"
	tpl_ipv6="$1"
	# Never render an IPv6 address that is not available on this server,
	# otherwise the web server would fail to bind on startup
	if [ -n "$tpl_ipv6" ] && [ ! -f "$HESTIA/data/ips/$tpl_ipv6" ]; then
		tpl_ipv6=''
	fi
	if [ -z "$tpl_ip" ] && [ -n "$tpl_ipv6" ]; then
		tpl_ip="[$tpl_ipv6]"
		tpl_ipv6=''
	fi
}

# Duplicate the IPv4 listen directives of a nginx config for the IPv6 address
# (dual-stack). All listen parameters (ssl, quic, reuseport, ...) are kept.
add_web_config_ipv6_listen() {
	local conf="$1" ipv4="${2//./[.]}" ipv6="$3"
	if [ -z "$ipv6" ] || [ -z "$2" ] || [[ "$2" == \[* ]]; then
		return 0
	fi
	sed -i -E "s/^([[:space:]]*listen[[:space:]]+)${ipv4}:([0-9]+)(.*)$/&\n\1[${ipv6}]:\2\3/" "$conf"
}

# Set WEBTPL_LOCATION to the folder of template $2 for web system $1 and fail if
# the template needs a PHP-FPM listener while the domain has no pool. An empty
# %backend_lsnr% is a syntax error that keeps the whole web server from starting.
check_web_backend() {
	WEBTPL_LOCATION="$WEBTPL/$1"
	if [ "$1" != "$PROXY_SYSTEM" ] && [ -n "$WEB_BACKEND" ] && [ -d "$WEBTPL_LOCATION/$WEB_BACKEND" ]; then
		if [ -f "$WEBTPL_LOCATION/$WEB_BACKEND/$2" ]; then
			# check for backend specific template
			WEBTPL_LOCATION="$WEBTPL/$1/$WEB_BACKEND"
		fi
	fi

	if [ -z "$backend_lsnr" ] && grep -qs '%backend_lsnr%' "$WEBTPL_LOCATION/$2"; then
		check_result "$E_NOTEXIST" "php-fpm pool for $domain doesn't exist"
	fi
}

# Add web config
add_web_config() {
	check_web_backend "$1" "$2"

	# Check if folder already exists
	if [ ! -d "$HOMEDIR/$user/conf/web/$domain" ]; then
		mkdir -p "$HOMEDIR/$user/conf/web/$domain/"
	fi

	conf="$HOMEDIR/$user/conf/web/$domain/$1.conf"
	if [[ "$2" =~ stpl$ ]]; then
		conf="$HOMEDIR/$user/conf/web/$domain/$1.ssl.conf"
	fi

	domain_idn=$domain
	format_domain_idn

	# Note: Removing or renaming template variables will lead to broken custom templates.
	#   -If possible custom templates should be automatically upgraded to use the new format
	#   -Alternatively a depreciation period with proper notifications should be considered

	docroot_escaped="$(sed_escape_replacement "$docroot")"
	sdocroot_escaped="$(sed_escape_replacement "$sdocroot")"

	prepare_web_ip_values "${local_ipv6:-$IP6}"

	# Local port of the web domain application (see func/app.sh). Port 9
	# (discard) has no listener, so a template without an app returns 502.
	app_port=$(grep -s -m1 -F "DOMAIN='$domain' " "$USER_DATA/app.conf" | grep -o " PORT='[0-9]*'" | tr -dc '0-9')
	app_port="${app_port:-9}"

	cat "${WEBTPL_LOCATION}/$2" \
		| sed -e "s|%ip%|$tpl_ip|g" \
			-e "s|%app_port%|$app_port|g" \
			-e "s|%domain%|$domain|g" \
			-e "s|%domain_idn%|$domain_idn|g" \
			-e "s|%alias%|${aliases//,/ }|g" \
			-e "s|%alias_idn%|${aliases_idn//,/ }|g" \
			-e "s|%alias_string%|$alias_string|g" \
			-e "s|%email%|info@$domain|g" \
			-e "s|%web_system%|$WEB_SYSTEM|g" \
			-e "s|%web_port%|$WEB_PORT|g" \
			-e "s|%web_ssl_port%|$WEB_SSL_PORT|g" \
			-e "s|%backend_lsnr%|$backend_lsnr|g" \
			-e "s|%rgroups%|$WEB_RGROUPS|g" \
			-e "s|%proxy_system%|$PROXY_SYSTEM|g" \
			-e "s|%proxy_port%|$PROXY_PORT|g" \
			-e "s|%proxy_ssl_port%|$PROXY_SSL_PORT|g" \
			-e "s/%proxy_extentions%/${PROXY_EXT//,/|}/g" \
			-e "s/%proxy_extensions%/${PROXY_EXT//,/|}/g" \
			-e "s|%user%|$user|g" \
			-e "s|%group%|$user|g" \
			-e "s|%home%|$HOMEDIR|g" \
			-e "s|%docroot%|$docroot_escaped|g" \
			-e "s|%sdocroot%|$sdocroot_escaped|g" \
			-e "s|%ssl_crt%|$ssl_crt|g" \
			-e "s|%ssl_key%|$ssl_key|g" \
			-e "s|%ssl_pem%|$ssl_pem|g" \
			-e "s|%ssl_ca_str%|$ssl_ca_str|g" \
			-e "s|%ssl_ca%|$ssl_ca|g" \
			> $conf

	add_web_config_ipv6_listen "$conf" "$tpl_ip" "$tpl_ipv6"
	process_http2_directive "$conf"
	if [ "$1" = "nginx" ]; then
		process_quic_reuseport_domain "$conf" "$local_ip" "$tpl_ipv6" "$tpl_ip"
	fi

	chown root:$user $conf
	chmod 640 $conf

	# HTTP/3 listener of the domain (SSL_HTTP3), kept in sync with the IP and
	# the template every time the nginx SSL config is written
	if [ "$1" = 'nginx' ] && [[ "$2" =~ stpl$ ]]; then
		write_web_http3_config "$user" "$domain" "$conf"
		open_http3_firewall_port web "$user" "$domain" "$conf"
	fi

	if [[ "$2" =~ stpl$ ]]; then
		rm -f /etc/$1/conf.d/domains/$domain.ssl.conf
		ln -s $conf /etc/$1/conf.d/domains/$domain.ssl.conf

		# Rename/Move extra SSL config files
		find=$(find $HOMEDIR/$user/conf/web/*.$domain.org* 2> /dev/null)
		for f in $find; do
			if [[ $f =~ .*/s(nginx|apache2)\.$domain\.conf(.*) ]]; then
				ServerType="${BASH_REMATCH[1]}"
				CustomConfigName="${BASH_REMATCH[2]}"
				if [ "$CustomConfigName" = "_letsencrypt" ]; then
					rm -f "$f"
					continue
				fi
				mv "$f" "$HOMEDIR/$user/conf/web/$domain/$ServerType.ssl.conf_old$CustomConfigName"
			fi
		done
	else
		rm -f /etc/$1/conf.d/domains/$domain.conf
		ln -s $conf /etc/$1/conf.d/domains/$domain.conf
		# Rename/Move extra config files
		find=$(find $HOMEDIR/$user/conf/web/*.$domain.org* 2> /dev/null)
		for f in $find; do
			if [[ $f =~ .*/(nginx|apache2)\.$domain\.conf(.*) ]]; then
				ServerType="${BASH_REMATCH[1]}"
				CustomConfigName="${BASH_REMATCH[2]}"
				if [ "$CustomConfigName" = "_letsencrypt" ]; then
					rm -f "$f"
					continue
				fi
				mv "$f" "$HOMEDIR/$user/conf/web/$domain/$ServerType.conf_old$CustomConfigName"
			elif [[ $f =~ .*/forcessl\.(nginx|apache2)\.$domain\.conf ]]; then
				ServerType="${BASH_REMATCH[1]}"
				mv "$f" "$HOMEDIR/$user/conf/web/$domain/$ServerType.forcessl.conf"
			fi
		done
	fi

	trigger="${2/.*pl/.sh}"
	if [ -x "${WEBTPL_LOCATION}/$trigger" ]; then
		$WEBTPL_LOCATION/$trigger \
			"$user" "$domain" "$tpl_ip" "$HOMEDIR" \
			"$HOMEDIR/$user/web/$domain/public_html"
	fi
}

# Get config top and bottom line number
get_web_config_lines() {
	tpl_lines=$(egrep -ni "name %domain_idn%" $1 | grep -w %domain_idn%)
	tpl_lines=$(echo "$tpl_lines" | cut -f 1 -d :)
	tpl_last_line=$(wc -l $1 | cut -f 1 -d ' ')
	if [ -z "$tpl_lines" ]; then
		check_result $E_PARSING "can't parse template $1"
	fi

	domain_idn=$domain
	format_domain_idn
	vhost_lines=$(grep -niF "name $domain_idn" $2)
	vhost_lines=$(echo "$vhost_lines" | egrep "$domain_idn($| |;)")
	vhost_lines=$(echo "$vhost_lines" | cut -f 1 -d :)
	if [ -z "$vhost_lines" ]; then
		check_result $E_PARSING "can't parse config $2"
	fi

	top_line=$((vhost_lines + 1 - tpl_lines))
	bottom_line=$((top_line - 1 + tpl_last_line))
	multi=$(sed -n "$top_line,$bottom_line p" $2 | grep ServerAlias | wc -l)
	if [ "$multi" -ge 2 ]; then
		bottom_line=$((bottom_line + multi - 1))
	fi
}

# Replace web config
replace_web_config() {
	conf="$HOMEDIR/$user/conf/web/$domain/$1.conf"
	if [[ "$2" =~ stpl$ ]]; then
		conf="$HOMEDIR/$user/conf/web/$domain/$1.ssl.conf"
	fi

	if [ -e "$conf" ]; then
		sed -i "s|$old|$new|g" $conf
	fi
}

# Delete web configuration
del_web_config() {
	conf="$HOMEDIR/$user/conf/web/$domain/$1.conf"
	local confname="$domain.conf"
	if [[ "$2" =~ stpl$ ]]; then
		conf="$HOMEDIR/$user/conf/web/$domain/$1.ssl.conf"
		confname="$domain.ssl.conf"
	fi

	# Clean up legacy configuration files
	if [ ! -e "$conf" ]; then
		local legacyconf="$HOMEDIR/$user/conf/web/$1.conf"
		if [[ "$2" =~ stpl$ ]]; then
			legacyconf="$HOMEDIR/$user/conf/web/s$1.conf"
		fi
		rm -f $legacyconf

		# Remove old global includes file
		rm -f /etc/$1/conf.d/hestia.conf
	fi

	# Remove domain configuration files and clean up symbolic links
	rm -f "$conf"

	if [ -n "$WEB_SYSTEM" ] && [ "$WEB_SYSTEM" = "$1" ]; then
		rm -f "/etc/$WEB_SYSTEM/conf.d/domains/$confname"
	fi
	if [ -n "$PROXY_SYSTEM" ] && [ "$PROXY_SYSTEM" = "$1" ]; then
		rm -f "/etc/$PROXY_SYSTEM/conf.d/domains/$confname"
	fi
}

# SSL certificate verification
is_web_domain_cert_valid() {
	if [ ! -e "$ssl_dir/$domain.crt" ]; then
		check_result "$E_NOTEXIST" "$ssl_dir/$domain.crt not found"
	fi

	if [ ! -e "$ssl_dir/$domain.key" ]; then
		check_result "$E_NOTEXIST" "$ssl_dir/$domain.key not found"
	fi

	crt_vrf=$(openssl verify $ssl_dir/$domain.crt 2>&1)
	if [ -n "$(echo $crt_vrf | grep 'unable to load')" ]; then
		check_result "$E_INVALID" "SSL Certificate is not valid"
	fi

	if [ -n "$(echo $crt_vrf | grep 'unable to get local issuer')" ]; then
		if [ ! -e "$ssl_dir/$domain.ca" ]; then
			check_result "$E_NOTEXIST" "Certificate Authority not found"
		fi
	fi

	if [ -e "$ssl_dir/$domain.ca" ]; then
		s1=$(openssl x509 -noout -in $ssl_dir/$domain.crt -issuer 2> /dev/null | cut -d = -f2-)
		s2=$(openssl x509 -noout -in $ssl_dir/$domain.ca -subject 2> /dev/null | cut -d = -f2-)
		if [ "$s1" != "$s2" ]; then
			check_result "$E_NOTEXIST" "SSL intermediate chain is not valid"
		fi
	fi

	key_vrf=$(grep 'PRIVATE KEY' $ssl_dir/$domain.key | wc -l)
	if [ "$key_vrf" -ne 2 ]; then
		check_result "$E_INVALID" "SSL Key is not valid"
	fi
	if [ -n "$(grep 'ENCRYPTED' $ssl_dir/$domain.key)" ]; then
		check_result "$E_FORBIDEN" "SSL Key is protected (remove pass_phrase)"
	fi

	if pgrep -x "openssl" > /dev/null; then
		pkill openssl
	fi

	openssl s_server -quiet -cert $ssl_dir/$domain.crt \
		-key $ssl_dir/$domain.key >> /dev/null 2>&1 &
	pid=$!
	sleep 0.5
	disown &> /dev/null
	kill $pid &> /dev/null
	check_result $? "ssl certificate key pair is not valid" $E_INVALID
}

#----------------------------------------------------------#
#                        DNS                               #
#----------------------------------------------------------#

# DNS template check
is_dns_template_valid() {
	if [ ! -e "$DNSTPL/$1.tpl" ]; then
		check_result "$E_NOTEXIST" "$1 dns template doesn't exist"
	fi
}

# DNS domain existence check
is_dns_domain_new() {
	dns=$(ls "$HESTIA"/data/users/*/dns/"$1".conf 2> /dev/null)
	if [ -n "$dns" ]; then
		if [ "$2" == 'dns' ]; then
			check_result "$E_EXISTS" "DNS domain $1 exists"
		fi
		dns_user=$(echo "$dns" | cut -f 7 -d /)
		if [ "$dns_user" != "$user" ]; then
			check_result "$E_EXISTS" "DNS domain $1 exists"
		fi
	fi
}

# Safely parse KEY='value' pairs of all records in a dns.conf file without
# using eval. One PHP call for the whole file: prints RECORD, TYPE, PRIORITY,
# VALUE, SUSPENDED, TIME, DATE and TTL of every record, each field terminated
# by a NUL byte.
parse_dns_records_file() {
	$HESTIA_PHP -- "$1" << 'EOPHP'
<?php
$file = $argv[1];
$allowed_keys = array('ID','RECORD','TYPE','PRIORITY','VALUE','SUSPENDED','TIME','DATE','TTL');
$fields = array('RECORD','TYPE','PRIORITY','VALUE','SUSPENDED','TIME','DATE','TTL');
$pattern = "/([A-Za-z](?:[A-Za-z0-9_]{0,64}[A-Za-z])?)='([^']*)'/";

$lines = file($file, FILE_IGNORE_NEW_LINES);
if ($lines === false) {
	fwrite(STDERR, "could not read $file");
	exit(1);
}

$output = '';
foreach ($lines as $line) {
	$matches = [];
	if (strpos($line, "\0") !== false || !preg_match_all($pattern, $line, $matches, PREG_SET_ORDER)) {
		fwrite(STDERR, "no key/value pairs in line: $line");
		exit(1);
	}

	$remainder = trim(preg_replace($pattern, '', $line));
	if ($remainder !== '') {
		fwrite(STDERR, "leftover content in line: $line");
		exit(1);
	}

	$result = [];
	foreach ($matches as $match) {
		[, $key, $value] = $match;
		if (!in_array($key, $allowed_keys, true)) {
			fwrite(STDERR, "invalid key $key in line: $line");
			exit(1);
		}
		$result[$key] = $value;
	}

	foreach ($fields as $field) {
		$output .= ($result[$field] ?? '') . "\0";
	}
}

echo $output;
EOPHP
}

# Update domain zone
update_domain_zone() {
	local serial_base=3000000000
	domain_param=$(grep -F "DOMAIN='$domain'" $USER_DATA/dns.conf)
	parse_object_kv_list "$domain_param"
	local zone_ttl="$TTL"
	local value_for_zone
	# idn2 fails when the locale is not UTF-8
	SOA=$(LC_ALL=C.UTF-8 idn2 --quiet "$SOA")
	if [ -z "$SERIAL" ]; then
		SERIAL=$serial_base
	fi
	if [[ "$domain" = *[![:ascii:]]* ]]; then
		domain_idn=$(LC_ALL=C.UTF-8 idn2 --quiet "$domain")
	else
		domain_idn=$domain
	fi

	# Set SOA refresh value based on TLD
	tld="${domain_idn##*.}"
	case "$tld" in
		de | cz | pl | pt)
			refresh=1800
			;;
		*)
			refresh=3600
			;;
	esac

	zn_conf="$HOMEDIR/$user/conf/dns/$domain.db"
	echo "\$TTL $zone_ttl
@    IN    SOA    $SOA.    root.$domain_idn. (
                                            $SERIAL
                                            14400
                                            $refresh
                                            1209600
                                            3600 )
" > "$zn_conf"

	local records_tmp
	records_tmp=$(mktemp)
	if ! parse_dns_records_file "$USER_DATA/dns/$domain.conf" > "$records_tmp"; then
		rm -f "$records_tmp"
		check_result "$E_INVALID" "invalid dns record format in $USER_DATA/dns/$domain.conf"
	fi

	# Don't overwrite the flag of the zone with the one of its last record
	local SUSPENDED
	while IFS= read -r -d '' RECORD && IFS= read -r -d '' TYPE \
		&& IFS= read -r -d '' PRIORITY && IFS= read -r -d '' VALUE \
		&& IFS= read -r -d '' SUSPENDED && IFS= read -r -d '' TIME \
		&& IFS= read -r -d '' DATE && IFS= read -r -d '' TTL; do

		# inherit zone TTL if record lacks explicit TTL value
		[ -z "$TTL" ] && TTL="$zone_ttl"

		RECORD=$(LC_ALL=C.UTF-8 idn2 --quiet "$RECORD")
		if [ "$TYPE" = 'CNAME' ] || [ "$TYPE" = 'MX' ]; then
			VALUE=$(LC_ALL=C.UTF-8 idn2 --quiet "$VALUE")
		elif [ "$TYPE" = 'SRV' ]; then
			# SRV value is "weight port target" (the priority is stored separately
			# in the PRIORITY field). Only the trailing target is a host name, so
			# parse the fields and convert just that, leaving the numeric
			# weight/port and a "." target (service unavailable) untouched.
			read -r srv_weight srv_port srv_target <<< "$VALUE"
			if [ "$srv_target" != "." ]; then
				srv_target=$(LC_ALL=C.UTF-8 idn2 --quiet "$srv_target")
			fi
			VALUE="$srv_weight $srv_port $srv_target"
		fi

		if [ "$TYPE" = 'TXT' ]; then
			# Restore single quotes before chunking so %quote% tokens are not split mid-way
			VALUE=${VALUE//%quote%/\'}
			txtlength=${#VALUE}
			if [ $txtlength -gt 255 ]; then
				already_chunked=0
				if [[ $VALUE == *"\" \""* ]] || [[ $VALUE == *"\"\""* ]]; then
					already_chunked=1
				fi
				if [ $already_chunked -eq 0 ]; then
					if [[ ${VALUE:0:1} = '"' ]]; then
						txtlength=$(($txtlength - 2))
						VALUE=${VALUE:1:txtlength}
					fi
					VALUE=$(echo "$VALUE" | fold -w 255 | xargs -I '$' echo -n '"$"')
				fi
			fi
		fi

		if [ "$SUSPENDED" != 'yes' ]; then
			value_for_zone=${VALUE//%quote%/\'}
			printf "%s\t%s\tIN\t%s\t%s\t%s\n" "$RECORD" "$TTL" "$TYPE" "$PRIORITY" "$value_for_zone" >> "$zn_conf"
		fi
	done < "$records_tmp"
	rm -f "$records_tmp"
}

# Update zone serial
update_domain_serial() {
	local serial_base=3000000000
	local serial_max=4294967295
	local zn_conf="$HOMEDIR/$user/conf/dns/$domain.db"
	local zn_serial
	local serial

	if [[ -f "$zn_conf" ]]; then
		zn_serial=$(head "$zn_conf" | grep -m1 'SOA' -A1 | tail -n1 | tr -d ' ')
	fi

	# Old format YYYYMMDDNN, years 2000-2029
	local old_format_re='^20[0-2][0-9](0[1-9]|1[0-2])(0[1-9]|[12][0-9]|3[01])[0-9]{2}$'

	if [[ -z "$zn_serial" ]] || [[ ! "$zn_serial" =~ ^[0-9]+$ ]] \
		|| [[ "$zn_serial" =~ $old_format_re ]]; then
		serial=$serial_base
	else
		serial=$((10#$zn_serial + 1))

		if ((serial > serial_max)); then
			serial=1
		fi
	fi

	serial=$(printf '%010u' "$serial")

	add_object_key 'dns' 'DOMAIN' "$domain" 'SERIAL' 'RECORDS'
	update_object_value 'dns' 'DOMAIN' "$domain" '$SERIAL' "$serial"
}

# Get next DNS record ID
get_next_dnsrecord() {
	if [ -z "$id" ]; then
		curr_str=$(grep "ID=" $USER_DATA/dns/$domain.conf | cut -f 2 -d \' \
			| sort -n | tail -n1)
		id="$((curr_str + 1))"
	fi
}

# Add AAAA records to the DNS template ($template_data) for every A record
# that points to the server. Mail exchangers keep their A record only, because
# Exim does not listen on IPv6. CNAME records (www, ftp, ...) follow their
# target automatically. Zones without IPv4 address lose their A records.
# Usage: add_dns_template_ipv6_records IP IPV6
add_dns_template_ipv6_records() {
	local ip="$1" ipv6="$2"
	local mx_hosts record_id aaaa_records='' record_line record_name
	if [ -z "$ipv6" ]; then
		return 0
	fi

	mx_hosts=$(echo "$template_data" | grep "TYPE='MX'" | sed -n "s/.*VALUE='\([^.']*\)\.%domain%\.'.*/\1/p")
	record_id=$(echo "$template_data" | sed -n "s/^ID='\([0-9]*\)'.*/\1/p" | sort -n | tail -n1)
	while IFS= read -r record_line; do
		if [[ "$record_line" != *"TYPE='A' "* ]] || [[ "$record_line" != *"VALUE='%ip%'"* ]]; then
			continue
		fi
		record_name=$(echo "$record_line" | sed -n "s/.*RECORD='\([^']*\)'.*/\1/p")
		if [ -n "$ip" ] && echo "$mx_hosts" | grep -qxF "$record_name"; then
			continue
		fi
		record_id=$((record_id + 1))
		aaaa_records="$aaaa_records"$'\n'"$(echo "$record_line" \
			| sed -e "s/^ID='[0-9]*'/ID='$record_id'/" \
				-e "s/TYPE='A' /TYPE='AAAA' /" \
				-e "s/VALUE='%ip%'/VALUE='$ipv6'/")"
	done <<< "$template_data"

	# IPv6-only zone: drop the A records and the IPv4 SPF mechanism
	if [ -z "$ip" ]; then
		template_data=$(echo "$template_data" | grep -v "TYPE='A' .*VALUE='%ip%'" | sed "s/ ip4:%ip%//")
	fi
	template_data="$template_data$aaaa_records"
}

# Print "IP6=<address>" of the web domain of the user that serves NAME (as
# domain or alias), nothing if NAME is not a web domain of the user
# Usage: get_web_domain_ipv6 NAME
get_web_domain_ipv6() {
	[ -f "$USER_DATA/web.conf" ] || return 0
	awk -v q="'" -v name="$1" '
		function value(key, s) {
			if (!match($0, "(^| )" key "=" q "[^" q "]*" q)) {
				return ""
			}
			s = substr($0, RSTART, RLENGTH)
			sub("^ ?" key "=" q, "", s)
			sub(q "$", "", s)
			return s
		}
		{
			n = split(value("DOMAIN") "," value("ALIAS"), names, ",")
			for (i = 1; i <= n; i++) {
				if (names[i] == name) {
					print "IP6=" value("IP6")
					exit
				}
			}
		}' "$USER_DATA/web.conf"
}

# Sort DNS records
sort_dns_records() {
	conf="$USER_DATA/dns/$domain.conf"
	cat $conf | sort -n -k 2 -t \' > $conf.tmp
	mv -f $conf.tmp $conf
}

# Check if this is a last record
is_dns_record_critical() {
	str=$(grep "ID='$id'" $USER_DATA/dns/$domain.conf)
	parse_object_kv_list "$str"
	if [ "$TYPE" = 'A' ] || [ "$TYPE" = 'NS' ]; then
		records=$(grep "TYPE='$TYPE'" $USER_DATA/dns/$domain.conf | wc -l)
		if [ $records -le 1 ]; then
			echo "Error: at least one $TYPE record should remain active"
			log_event "$E_INVALID" "$ARGUMENTS"
			exit "$E_INVALID"
		fi
	fi
}

# Check if dns record is valid
is_dns_fqnd() {
	t=$1
	r=$2
	if [ "$t" = 'SRV' ]; then
		first_field=$(echo "$r" | awk '{print $1}')
		last_field=$(echo "$r" | awk '{print $NF}')
		if [ "$first_field" = "." ] || [ "$last_field" = "." ]; then
			return
		fi
	fi
	fqdn_type=$(echo $t | grep "^NS\|CNAME\|MX\|PTR\|SRV")
	tree_length=3
	if [[ $t = 'CNAME' || $t = 'MX' || $t = 'PTR' ]]; then
		tree_length=2
	fi
	if [ -n "$fqdn_type" ]; then
		dots=$(echo $dvalue | grep -o "\." | wc -l)
		if [ "$dots" -lt "$tree_length" ]; then
			r=$(echo $r | sed -e "s/\.$//")
			msg="$t record $r should be a fully qualified domain name (FQDN)"
			echo "Error: $msg"
			log_event "$E_INVALID" "$ARGUMENTS"
			exit "$E_INVALID"
		fi
	fi
}

# Validate nameserver
is_dns_nameserver_valid() {
	d=$1
	t=$2
	r=$3
	if [ "$t" = 'NS' ]; then
		remote=$(echo $r | grep ".$domain.$")
		if [ -n "$remote" ]; then
			zone=$USER_DATA/dns/$d.conf
			a_record=${r%.$d.}
			n_record=$(grep "RECORD='$a_record'" $zone | grep "TYPE='A'")
			if [ -z "$n_record" ]; then
				check_result "$E_NOTEXIST" "IN A $a_record.$d does not exist"
			fi
		fi
	fi
}

#----------------------------------------------------------#
#                       MAIL                               #
#----------------------------------------------------------#

# Mail domain existence check
is_mail_domain_new() {
	mail=$(ls "$HESTIA"/data/users/*/mail/"$1".conf 2> /dev/null)
	if [ -n "$mail" ]; then
		if [ "$2" == 'mail' ]; then
			check_result $E_EXISTS "Mail domain $1 exists"
		fi
		mail_user=$(echo "$mail" | cut -f 7 -d /)
		if [ "$mail_user" != "$user" ]; then
			check_result "$E_EXISTS" "Mail domain $1 exists"
		fi
	fi
	mail_sub=$(echo "$1" | cut -f 1 -d .)
	mail_nosub=$(echo "$1" | cut -f 1 -d . --complement)
	for mail_reserved in $(echo "mail $WEBMAIL_ALIAS"); do
		if [ -n "$(ls "$HESTIA"/data/users/*/mail/"$mail_reserved.$1.conf" 2> /dev/null)" ]; then
			if [ "$2" == 'mail' ]; then
				check_result "$E_EXISTS" "Required subdomain \"$mail_reserved.$1\" already exists"
			fi
		fi
		if [ -n "$(ls "$HESTIA"/data/users/*/mail/"$mail_nosub.conf" 2> /dev/null)" ] && [ "$mail_sub" = "$mail_reserved" ]; then
			if [ "$2" == 'mail' ]; then
				check_result "$E_INVALID" "The subdomain \"$mail_sub.\" is reserved by \"$mail_nosub\""
			fi
		fi
	done
}

# Checking mail account existence
is_mail_new() {
	check_acc=$(grep "ACCOUNT='$1'" $USER_DATA/mail/$domain.conf)
	if [ -n "$check_acc" ]; then
		check_result "$E_EXISTS" "mail account $1 already exists"
	fi
	check_als=$(awk -F "ALIAS='" '{print $2}' $USER_DATA/mail/$domain.conf)
	match=$(echo "$check_als" | cut -f 1 -d "'" | grep $1)
	if [ -n "$match" ]; then
		parse_object_kv_list $(grep "ALIAS='$match'" $USER_DATA/mail/$domain.conf)
		check_als=$(echo ",$ALIAS," | grep ",$1,")
		if [ -n "$check_als" ]; then
			check_result "$E_EXISTS" "mail alias $1 already exists"
		fi
	fi
}

# Add mail server SSL configuration
add_mail_ssl_config() {
	# Ensure that SSL certificate directories exists
	if [ ! -d "$HOMEDIR/$user/conf/mail/$domain/ssl/" ]; then
		mkdir -p $HOMEDIR/$user/conf/mail/$domain/ssl/
	fi

	if [ ! -d "$HESTIA/ssl/mail" ]; then
		mkdir -p $HESTIA/ssl/mail
	fi

	if [ ! -d /etc/dovecot/conf.d/domains ]; then
		mkdir -p /etc/dovecot/conf.d/domains
	fi

	# Add certificate to Hestia user configuration data directory
	if [ -f "$ssl_dir/$domain.crt" ]; then
		cp -f $ssl_dir/$domain.crt $USER_DATA/ssl/mail.$domain.crt
		cp -f $ssl_dir/$domain.key $USER_DATA/ssl/mail.$domain.key
		cp -f $ssl_dir/$domain.crt $USER_DATA/ssl/mail.$domain.pem
		if [ -e "$ssl_dir/$domain.ca" ]; then
			cp -f $ssl_dir/$domain.ca $USER_DATA/ssl/mail.$domain.ca
			echo >> $USER_DATA/ssl/mail.$domain.pem
			cat $USER_DATA/ssl/mail.$domain.ca >> $USER_DATA/ssl/mail.$domain.pem
		fi
	fi

	chmod 660 $USER_DATA/ssl/mail.$domain.*

	# Add certificate to user home directory
	cp -f $USER_DATA/ssl/mail.$domain.crt $HOMEDIR/$user/conf/mail/$domain/ssl/$domain.crt
	cp -f $USER_DATA/ssl/mail.$domain.key $HOMEDIR/$user/conf/mail/$domain/ssl/$domain.key
	cp -f $USER_DATA/ssl/mail.$domain.pem $HOMEDIR/$user/conf/mail/$domain/ssl/$domain.pem
	if [ -e "$USER_DATA/ssl/mail.$domain.ca" ]; then
		cp -f $USER_DATA/ssl/mail.$domain.ca $HOMEDIR/$user/conf/mail/$domain/ssl/$domain.ca
	fi

	# Clean up dovecot configuration (if it exists)
	if [ -f /etc/dovecot/conf.d/domains/$domain.conf ]; then
		rm -f /etc/dovecot/conf.d/domains/$domain.conf
	fi

	# Check if using custom / wildcard mail certificate
	wildcard_domain="\\*.$(echo "$domain" | cut -f 1 -d . --complement)"
	mail_cert_match=$($BIN/v-list-mail-domain-ssl $user $domain | awk '/SUBJECT|ALIASES/' | grep -wE " $domain| $wildcard_domain")
	dovecot_version="$(dovecot --version | cut -f -2 -d .)"

	if [ -n "$mail_cert_match" ]; then
		if [[ "$dovecot_version" = "2.4" ]]; then
			# Add domain SSL configuration to dovecot
			echo "" >> /etc/dovecot/conf.d/domains/$domain.conf
			echo "local_name $domain {" >> /etc/dovecot/conf.d/domains/$domain.conf
			echo "  ssl_server_cert_file = $HOMEDIR/$user/conf/mail/$domain/ssl/$domain.pem" >> /etc/dovecot/conf.d/domains/$domain.conf
			echo "  ssl_server_key_file = $HOMEDIR/$user/conf/mail/$domain/ssl/$domain.key" >> /etc/dovecot/conf.d/domains/$domain.conf
			echo "}" >> /etc/dovecot/conf.d/domains/$domain.conf
		else
			echo "" >> /etc/dovecot/conf.d/domains/$domain.conf
			echo "local_name $domain {" >> /etc/dovecot/conf.d/domains/$domain.conf
			echo "  ssl_cert = <$HOMEDIR/$user/conf/mail/$domain/ssl/$domain.pem" >> /etc/dovecot/conf.d/domains/$domain.conf
			echo "  ssl_key = <$HOMEDIR/$user/conf/mail/$domain/ssl/$domain.key" >> /etc/dovecot/conf.d/domains/$domain.conf
			echo "}" >> /etc/dovecot/conf.d/domains/$domain.conf
		fi
		# Add domain SSL configuration to exim4
		ln -s $HOMEDIR/$user/conf/mail/$domain/ssl/$domain.pem $HESTIA/ssl/mail/$domain.crt
		ln -s $HOMEDIR/$user/conf/mail/$domain/ssl/$domain.key $HESTIA/ssl/mail/$domain.key
	fi

	# Add domain SSL configuration to dovecot
	if [[ "$dovecot_version" = "2.4" ]]; then
		# Add domain SSL configuration to dovecot
		echo "" >> /etc/dovecot/conf.d/domains/$domain.conf
		echo "local_name mail.$domain {" >> /etc/dovecot/conf.d/domains/$domain.conf
		echo "  ssl_server_cert_file = $HOMEDIR/$user/conf/mail/$domain/ssl/$domain.pem" >> /etc/dovecot/conf.d/domains/$domain.conf
		echo "  ssl_server_key_file = $HOMEDIR/$user/conf/mail/$domain/ssl/$domain.key" >> /etc/dovecot/conf.d/domains/$domain.conf
		echo "}" >> /etc/dovecot/conf.d/domains/$domain.conf
	else
		echo "" >> /etc/dovecot/conf.d/domains/$domain.conf
		echo "local_name mail.$domain {" >> /etc/dovecot/conf.d/domains/$domain.conf
		echo "  ssl_cert = <$HOMEDIR/$user/conf/mail/$domain/ssl/$domain.pem" >> /etc/dovecot/conf.d/domains/$domain.conf
		echo "  ssl_key = <$HOMEDIR/$user/conf/mail/$domain/ssl/$domain.key" >> /etc/dovecot/conf.d/domains/$domain.conf
		echo "}" >> /etc/dovecot/conf.d/domains/$domain.conf
	fi

	# Add domain SSL configuration to exim4
	ln -s $HOMEDIR/$user/conf/mail/$domain/ssl/$domain.pem $HESTIA/ssl/mail/mail.$domain.crt
	ln -s $HOMEDIR/$user/conf/mail/$domain/ssl/$domain.key $HESTIA/ssl/mail/mail.$domain.key

	# Set correct permissions on certificates
	chmod 0750 $HOMEDIR/$user/conf/mail/$domain/ssl
	chown -R $MAIL_USER:mail $HOMEDIR/$user/conf/mail/$domain/ssl
	chmod 0644 $HOMEDIR/$user/conf/mail/$domain/ssl/*
	chown -h $user:mail $HOMEDIR/$user/conf/mail/$domain/ssl/*
	chmod -R 0644 $HESTIA/ssl/mail/*
	chown -h $user:mail $HESTIA/ssl/mail/*
}

# Delete SSL support for mail domain
del_mail_ssl_config() {
	# Check to prevent accidental removal of mismatched certificate
	wildcard_domain="\\*.$(echo "$domain" | cut -f 1 -d . --complement)"
	mail_cert_match=$($BIN/v-list-mail-domain-ssl $user $domain | awk '/SUBJECT|ALIASES/' | grep -wE " $domain| $wildcard_domain")

	# Remove old mail certificates
	rm -f $HOMEDIR/$user/conf/mail/$domain/ssl/*

	# Remove dovecot configuration
	rm -f /etc/dovecot/conf.d/domains/$domain.conf

	# Remove SSL vhost configuration
	rm -f $HOMEDIR/$user/conf/mail/$domain/*.*ssl.conf
	rm -f /etc/$WEB_SYSTEM/conf.d/domains/$WEBMAIL_ALIAS.$domain.ssl.conf
	rm -f /etc/$PROXY_SYSTEM/conf.d/domains/$WEBMAIL_ALIAS.$domain.ssl.conf

	# Remove SSL certificates
	rm -f $HOMEDIR/$user/conf/mail/$domain/ssl/*
	if [ -n "$mail_cert_match" ]; then
		rm -f $HESTIA/ssl/mail/$domain.crt $HESTIA/ssl/mail/$domain.key
	fi
	rm -f $HESTIA/ssl/mail/mail.$domain.crt $HESTIA/ssl/mail/mail.$domain.key
}

# Delete generated certificates from user configuration data directory
del_mail_ssl_certificates() {
	rm -f $USER_DATA/ssl/mail.$domain.ca
	rm -f $USER_DATA/ssl/mail.$domain.crt
	rm -f $USER_DATA/ssl/mail.$domain.key
	rm -f $USER_DATA/ssl/mail.$domain.pem
	rm -f $HOMEDIR/$user/conf/mail/$domain/ssl/*
}

# Set owner and permissions of the exim configuration directory of a mail domain
# ($HOMEDIR/$user/conf/mail/$domain). Only root may add files to it: the web server
# includes the webmail configuration from this directory as root, and dovecot runs
# the mail processes of every user with group mail. exim, dovecot and the mail
# processes only read here.
# Mode 751 and not 750: a dovecot configuration without "extra_groups = mail" opens
# passwd as its owner and only passes through the directory.
set_mail_domain_conf_permissions() {
	local mail_user="$MAIL_USER" owner
	local -a owners=(-user root)
	if [ -z "$mail_user" ]; then
		mail_user='exim'
		if [ "$MAIL_SYSTEM" = 'exim4' ]; then
			mail_user='Debian-exim'
		fi
	fi
	# find stops with an error on a user name that doesn't exist
	for owner in "$mail_user" dovecot; do
		if id -u "$owner" > /dev/null 2>&1; then
			owners+=(-o -user "$owner")
		fi
	done

	(
		# Work in the directory itself, so nothing here follows a link
		cd_user_dir "$user" "conf/mail/$domain" || exit $?
		chown root:mail . || exit 1
		chmod 751 . || exit 1
		# Files of any other owner were not created by Hestia and are left as
		# they are. smtp_relay.conf is read by the smtp transport, which runs as
		# the mail user without its supplementary groups: it must belong to the
		# mail user, group mail alone is not enough.
		find . -maxdepth 1 -type f \( ! -name '*.conf*' -o -name 'smtp_relay.conf' \) \
			\( "${owners[@]}" \) \
			-exec chown -h "$mail_user:mail" {} + -exec chmod 640 {} +
		# The webmail configuration (*.conf*) is read by the web server only.
		# Older versions gave custom files (*.conf_*) to the mail user on a
		# rebuild, writable by group mail.
		find . -maxdepth 1 -type f -name '*.conf*' ! -name 'smtp_relay.conf' \
			\( "${owners[@]}" \) \
			-exec chown -h root {} + -exec chmod go-w {} +
		if [ "$IMAP_SYSTEM" = 'dovecot' ] && [ -f ./passwd ] && [ ! -L ./passwd ]; then
			chown -h dovecot:mail ./passwd
		fi
	)
}

# Add webmail config
add_webmail_config() {
	mkdir -p "$HOMEDIR/$user/conf/mail/$domain"
	conf="$HOMEDIR/$user/conf/mail/$domain/$1.conf"
	if [[ "$2" =~ stpl$ ]]; then
		conf="$HOMEDIR/$user/conf/mail/$domain/$1.ssl.conf"
	fi

	domain_idn=$domain
	format_domain_idn

	ssl_crt="$HOMEDIR/$user/conf/mail/$domain/ssl/$domain.crt"
	ssl_key="$HOMEDIR/$user/conf/mail/$domain/ssl/$domain.key"
	ssl_pem="$HOMEDIR/$user/conf/mail/$domain/ssl/$domain.pem"
	ssl_ca="$HOMEDIR/$user/conf/mail/$domain/ssl/$domain.ca"

	override_alias=""
	if [ "$WEBMAIL_ALIAS" != "mail" ]; then
		override_alias="mail.$domain"
		override_alias_idn="mail.$domain_idn"
	fi

	# Note: Removing or renaming template variables will lead to broken custom templates.
	#   -If possible custom templates should be automatically upgraded to use the new format
	#   -Alternatively a depreciation period with proper notifications should be considered

	# Webmail inherits the IPv6 address of the web domain, mail-only domains use
	# the first IPv6 address available to the user
	webmail_ipv6="$local_ipv6"
	if [ -z "$webmail_ipv6" ]; then
		if [ -n "$(grep -F "DOMAIN='$domain'" "$USER_DATA/web.conf" 2> /dev/null)" ]; then
			webmail_ipv6=$(get_object_value 'web' 'DOMAIN' "$domain" '$IP6')
		elif declare -F get_user_ip6s > /dev/null; then
			webmail_ipv6=$(get_user_ip6s | head -n1)
		fi
	fi
	prepare_web_ip_values "$webmail_ipv6"

	cat $MAILTPL/$1/$2 \
		| sed -e "s|%ip%|$tpl_ip|g" \
			-e "s|%domain%|$WEBMAIL_ALIAS.$domain|g" \
			-e "s|%domain_idn%|$WEBMAIL_ALIAS.$domain_idn|g" \
			-e "s|%root_domain%|$domain|g" \
			-e "s|%alias%|$override_alias|g" \
			-e "s|%alias_idn%|$override_alias_idn|g" \
			-e "s|%alias_string%|$alias_string|g" \
			-e "s|%email%|info@$domain|g" \
			-e "s|%web_system%|$WEB_SYSTEM|g" \
			-e "s|%web_port%|$WEB_PORT|g" \
			-e "s|%web_ssl_port%|$WEB_SSL_PORT|g" \
			-e "s|%backend_lsnr%|$backend_lsnr|g" \
			-e "s|%rgroups%|$WEB_RGROUPS|g" \
			-e "s|%proxy_system%|$PROXY_SYSTEM|g" \
			-e "s|%proxy_port%|$PROXY_PORT|g" \
			-e "s|%proxy_ssl_port%|$PROXY_SSL_PORT|g" \
			-e "s/%proxy_extensions%/${PROXY_EXT//,/|}/g" \
			-e "s|%user%|$user|g" \
			-e "s|%group%|$user|g" \
			-e "s|%home%|$HOMEDIR|g" \
			-e "s|%docroot%|$docroot|g" \
			-e "s|%sdocroot%|$sdocroot|g" \
			-e "s|%ssl_crt%|$ssl_crt|g" \
			-e "s|%ssl_key%|$ssl_key|g" \
			-e "s|%ssl_pem%|$ssl_pem|g" \
			-e "s|%ssl_ca_str%|$ssl_ca_str|g" \
			-e "s|%ssl_ca%|$ssl_ca|g" \
			> $conf

	add_web_config_ipv6_listen "$conf" "$tpl_ip" "$tpl_ipv6"
	process_http2_directive "$conf"

	chown root:$user $conf
	chmod 640 $conf

	# HTTP/3 listener of the webmail (SSL_HTTP3), kept in sync with the IP and
	# the template every time the nginx SSL webmail config is written
	if [ "$1" = 'nginx' ] && [[ "$2" =~ stpl$ ]]; then
		write_mail_http3_config "$user" "$domain" "$conf"
		open_http3_firewall_port mail "$user" "$domain" "$conf"
	fi

	if [[ "$2" =~ stpl$ ]]; then
		if [ -n "$WEB_SYSTEM" ]; then
			forcessl="$HOMEDIR/$user/conf/mail/$domain/$WEB_SYSTEM.forcessl.conf"
			rm -f /etc/$1/conf.d/domains/$WEBMAIL_ALIAS.$domain.ssl.conf
			ln -s $conf /etc/$1/conf.d/domains/$WEBMAIL_ALIAS.$domain.ssl.conf
		fi
		if [ -n "$PROXY_SYSTEM" ]; then
			forcessl="$HOMEDIR/$user/conf/mail/$domain/$PROXY_SYSTEM.forcessl.conf"
			rm -f /etc/$1/conf.d/domains/$WEBMAIL_ALIAS.$domain.ssl.conf
			ln -s $conf /etc/$1/conf.d/domains/$WEBMAIL_ALIAS.$domain.ssl.conf
		fi

		# Add rewrite rules to force HTTPS/SSL connections
		if [ -n "$PROXY_SYSTEM" ] || [ "$WEB_SYSTEM" = 'nginx' ]; then
			echo 'return 301 https://$server_name$request_uri;' > $forcessl
		else
			echo 'RewriteEngine On' > $forcessl
			echo 'RewriteRule ^(.*)$ https://%{HTTP_HOST}$1 [R=301,L]' >> $forcessl
		fi

		# Remove old configurations
		find $HOMEDIR/$user/conf/mail/ -maxdepth 1 -type f \( -name "$domain.*" -o -name "ssl.$domain.*" -o -name "*nginx.$domain.*" \) -exec rm {} \;
	else
		if [ -n "$WEB_SYSTEM" ]; then
			rm -f /etc/$1/conf.d/domains/$WEBMAIL_ALIAS.$domain.conf
			ln -s $conf /etc/$1/conf.d/domains/$WEBMAIL_ALIAS.$domain.conf
		fi
		if [ -n "$PROXY_SYSTEM" ]; then
			rm -f /etc/$1/conf.d/domains/$WEBMAIL_ALIAS.$domain.conf
			ln -s $conf /etc/$1/conf.d/domains/$WEBMAIL_ALIAS.$domain.conf
		fi
		# Clear old configurations
		find $HOMEDIR/$user/conf/mail/ -maxdepth 1 -type f \( -name "$domain.*" \) -exec rm {} \;
	fi
}

# Delete webmail support
del_webmail_config() {
	if [ -n "$WEB_SYSTEM" ]; then
		rm -f $HOMEDIR/$user/conf/mail/$domain/$WEB_SYSTEM.conf
		rm -f /etc/$WEB_SYSTEM/conf.d/domains/$WEBMAIL_ALIAS.$domain.conf
	fi

	if [ -n "$PROXY_SYSTEM" ]; then
		rm -f $HOMEDIR/$user/conf/mail/$domain/$PROXY_SYSTEM.*conf
		rm -f /etc/$PROXY_SYSTEM/conf.d/domains/$WEBMAIL_ALIAS.$domain.conf
	fi
}

# Delete SSL webmail support
del_webmail_ssl_config() {
	if [ -n "$WEB_SYSTEM" ]; then
		rm -f $HOMEDIR/$user/conf/mail/$domain/$WEB_SYSTEM.*ssl.conf
		rm -f /etc/$WEB_SYSTEM/conf.d/domains/$WEBMAIL_ALIAS.$domain.ssl.conf
	fi

	if [ -n "$PROXY_SYSTEM" ]; then
		rm -f $HOMEDIR/$user/conf/mail/$domain/$PROXY_SYSTEM.*ssl.conf
		rm -f /etc/$PROXY_SYSTEM/conf.d/domains/$WEBMAIL_ALIAS.$domain.ssl.conf
	fi
}

#----------------------------------------------------------#
#                        CMN                               #
#----------------------------------------------------------#

# Checking domain existence
is_domain_new() {
	type=$1
	local object objects
	IFS=',' read -ra objects <<< "$2"
	for object in "${objects[@]}"; do
		# Trim leading whitespace
		object="${object#"${object%%[![:space:]]*}"}"
		# Trim trailing whitespace
		object="${object%"${object##*[![:space:]]}"}"
		[ -z "$object" ] && continue
		if [ -n "$WEB_SYSTEM" ]; then
			is_web_domain_new "$object" "$type"
			is_web_alias_new "$object" "$type"
		fi
		if [ -n "$DNS_SYSTEM" ]; then
			is_dns_domain_new "$object" "$type"
		fi
		if [ -n "$MAIL_SYSTEM" ]; then
			is_mail_domain_new "$object" "$type"
		fi
	done
}

# Get domain variables
get_domain_values() {
	parse_object_kv_list $(grep -F "DOMAIN='$domain'" $USER_DATA/$1.conf)
}

#----------------------------------------------------------#
# 2 Char domain name detection                             #
#----------------------------------------------------------#

is_valid_extension() {
	local psl
	psl="https://publicsuffix.org/list/public_suffix_list.dat"
	if [ ! -e "$HESTIA/data/extensions/public_suffix_list.dat" ]; then
		mkdir -p "$HESTIA/data/extensions/"
		chmod 750 "$HESTIA/data/extensions/"
		if /usr/bin/wget --tries=3 --timeout=15 --read-timeout=15 --waitretry=3 --no-dns-cache --quiet -O "$HESTIA/data/extensions/public_suffix_list.dat.tmp" "$psl"; then
			mv "$HESTIA/data/extensions/public_suffix_list.dat.tmp" "$HESTIA/data/extensions/public_suffix_list.dat"
		else
			rm -f "$HESTIA/data/extensions/public_suffix_list.dat.tmp"
		fi
	elif find "$HESTIA/data/extensions/public_suffix_list.dat" -mtime +7 2> /dev/null | grep -q .; then
		mv "$HESTIA/data/extensions/public_suffix_list.dat" "$HESTIA/data/extensions/public_suffix_list.dat.save"
		if /usr/bin/wget --tries=3 --timeout=15 --read-timeout=15 --waitretry=3 --no-dns-cache --quiet -O "$HESTIA/data/extensions/public_suffix_list.dat.tmp" "$psl"; then
			mv "$HESTIA/data/extensions/public_suffix_list.dat.tmp" "$HESTIA/data/extensions/public_suffix_list.dat"
			rm -f "$HESTIA/data/extensions/public_suffix_list.dat.save"
		else
			rm -f "$HESTIA/data/extensions/public_suffix_list.dat.tmp"
			mv "$HESTIA/data/extensions/public_suffix_list.dat.save" "$HESTIA/data/extensions/public_suffix_list.dat"
		fi
	fi
	if [ ! -e "$HESTIA/data/extensions/public_suffix_list.dat" ]; then
		check_result "$E_NOTEXIST" "public_suffix_list.dat not found"
	fi
	test_domain=$(idn2 -d "$1")
	extension="${test_domain##*.}"
	exten=$(grep -Fx "$extension" "$HESTIA/data/extensions/public_suffix_list.dat")
}

is_valid_2_part_extension() {
	local psl
	psl="https://publicsuffix.org/list/public_suffix_list.dat"
	if [ ! -e "$HESTIA/data/extensions/public_suffix_list.dat" ]; then
		mkdir -p "$HESTIA/data/extensions/"
		chmod 750 "$HESTIA/data/extensions/"
		if /usr/bin/wget --tries=3 --timeout=15 --read-timeout=15 --waitretry=3 --no-dns-cache --quiet -O "$HESTIA/data/extensions/public_suffix_list.dat.tmp" "$psl"; then
			mv "$HESTIA/data/extensions/public_suffix_list.dat.tmp" "$HESTIA/data/extensions/public_suffix_list.dat"
		else
			rm -f "$HESTIA/data/extensions/public_suffix_list.dat.tmp"
		fi
	elif find "$HESTIA/data/extensions/public_suffix_list.dat" -mtime +7 2> /dev/null | grep -q .; then
		mv "$HESTIA/data/extensions/public_suffix_list.dat" "$HESTIA/data/extensions/public_suffix_list.dat.save"
		if /usr/bin/wget --tries=3 --timeout=15 --read-timeout=15 --waitretry=3 --no-dns-cache --quiet -O "$HESTIA/data/extensions/public_suffix_list.dat.tmp" "$psl"; then
			mv "$HESTIA/data/extensions/public_suffix_list.dat.tmp" "$HESTIA/data/extensions/public_suffix_list.dat"
			rm -f "$HESTIA/data/extensions/public_suffix_list.dat.save"
		else
			rm -f "$HESTIA/data/extensions/public_suffix_list.dat.tmp"
			mv "$HESTIA/data/extensions/public_suffix_list.dat.save" "$HESTIA/data/extensions/public_suffix_list.dat"
		fi
	fi
	if [ ! -e "$HESTIA/data/extensions/public_suffix_list.dat" ]; then
		check_result "$E_NOTEXIST" "public_suffix_list.dat not found"
	fi
	test_domain=$(idn2 -d "$1")
	extension=$(/bin/echo "${test_domain}" | awk -F. '{print $(NF-1)"."$NF}')
	exten=$(grep -Fx "$extension" "$HESTIA/data/extensions/public_suffix_list.dat")
}

get_base_domain() {
	test_domain=$1
	is_valid_extension "$test_domain"
	if [ $? -ne 0 ]; then
		basedomain=$(/bin/echo "${test_domain}" | /usr/bin/rev | /usr/bin/cut -d "." --output-delimiter="." -f 1-2 | /usr/bin/rev)
	else
		is_valid_2_part_extension "$test_domain"
		if [ $? -ne 0 ]; then
			basedomain=$(/bin/echo "${test_domain}" | /usr/bin/rev | /usr/bin/cut -d "." --output-delimiter="." -f 1-2 | /usr/bin/rev)
		else
			extension=$(/bin/echo "${test_domain}" | /usr/bin/rev | /usr/bin/cut -d "." --output-delimiter="." -f 1-2 | /usr/bin/rev)
			partdomain=$(/bin/echo "${test_domain}" | /usr/bin/rev | /usr/bin/cut -d "." --output-delimiter="." -f 3 | /usr/bin/rev)
			basedomain="$partdomain.$extension"
		fi
	fi
}

is_base_domain_owner() {
	for object in ${1//,/ }; do
		if [ "$object" != "none" ]; then
			get_base_domain $object
			web=$(grep -F -H -h "DOMAIN='$basedomain'" $HESTIA/data/users/*/web.conf)
			if [ "$ENFORCE_SUBDOMAIN_OWNERSHIP" = "yes" ]; then
				if [ -n "$web" ]; then
					parse_object_kv_list "$web"
					if [ -z "$ALLOW_USERS" ] || [ "$ALLOW_USERS" != "yes" ]; then
						# Don't care if $basedomain all ready exists only if the owner is of the base domain is the current user
						check=$(is_domain_new "" $basedomain)
						if [ $? -ne 0 ]; then
							echo "Error: Unable to add $object. $basedomain belongs to a different user"
							exit 4
						fi
					fi
				else
					check=$(is_domain_new "" "$basedomain")
					if [ $? -ne 0 ]; then
						echo "Error: Unable to add $object. $basedomain belongs to a different user"
						exit 4
					fi
				fi
			fi
		fi
	done
}

#----------------------------------------------------------#
#           Process "http2" directive for NGINX            #
#----------------------------------------------------------#

process_http2_directive() {
	# Edit the matching lines in place, they can't be used as sed patterns
	# since IPv6 addresses are written in brackets
	local http2_listen='listen.*(\bssl\b(\s|.+){1,}\bhttp2\b|\bhttp2\b(\s|.+){1,}\bssl\b).*;'
	if [ -e /etc/nginx/conf.d/http2-directive.conf ]; then
		sed -i -E "/$http2_listen/ s/\shttp2//" "$1"
	else
		if version_ge "$(nginx -v 2>&1 | cut -d'/' -f2)" "1.25.1"; then
			echo "http2 on;" > /etc/nginx/conf.d/http2-directive.conf

			sed -i -E "/$http2_listen/ s/\shttp2//" "$1"
		else
			listen_ssl="$(grep -E "listen.*\s\bssl\b\s*.*;" "$1")"
			listen_http2="$(grep -E "$http2_listen" "$1")"

			if [ -n "$listen_ssl" ] && [ -z "$listen_http2" ]; then
				sed -i -E '/listen.*\s\bssl\b\s*.*;/ s/\sssl/ ssl http2/' "$1"
			fi
		fi
	fi
}

#----------------------------------------------------------#
#                  HTTP/3 (QUIC) for NGINX                 #
#----------------------------------------------------------#

# HTTP/3 runs over UDP. Without "reuseport", all nginx workers share one UDP
# socket, so packets of a QUIC connection can be read by a worker that does not
# own that connection and are dropped. Clients then see page loads that stall
# for seconds. With "reuseport", every worker gets its own socket and the kernel
# keeps each connection on one worker.
#
# nginx allows "reuseport" only once per address:port, while Hestia renders one
# config per domain from shared templates. So the option is set once, in the
# per-IP config (/etc/nginx/conf.d/<ip>.conf), and removed from domain configs.

# HTTP/3 needs nginx built with the http_v3_module (nginx.org packages are)
is_nginx_http3_supported() {
	nginx -V 2>&1 | grep -q 'http_v3_module'
}

# Check that no other service (a VPN for example) uses a UDP port. nginx would
# fail to start with a QUIC listener there, and "nginx -t" does not notice.
is_quic_port_free() {
	local ip="$1" port="$2"
	! ss -Hulnp "sport = :$port" 2> /dev/null | grep -v '("nginx"' \
		| awk '{print $4}' | sed -E 's/(%[^:]*)?:[0-9]+$//' \
		| grep -qxF -e "$ip" -e '0.0.0.0' -e '*' -e '[::]'
}

# Add "listen <ip>:<port> quic reuseport;" to a per-IP config, next to its
# default SSL listener. Does nothing if nginx has no HTTP/3 module, the file
# already has a QUIC listener or another service uses the UDP port.
process_quic_reuseport_ip() {
	local conf="$1" backup listen
	[ -f "$conf" ] || return 0
	is_nginx_http3_supported || return 0
	grep -qE '^\s*listen\s+\S+\s+quic\b' "$conf" && return 0
	listen=$(grep -E '^\s*listen\s.*\bdefault_server\b' "$conf" | grep -m1 -E '\bssl\b' | awk '{print $2}')
	# Only "address:port" listeners: a bare port can't be split into both
	[[ "$listen" == *:* ]] || return 0
	is_quic_port_free "${listen%:*}" "${listen##*:}" || return 0

	backup=$(mktemp)
	cat "$conf" > "$backup"
	sed -i -E '/^\s*listen\s+\S+\s.*\bdefault_server\b.*\bssl\b|^\s*listen\s+\S+\s.*\bssl\b.*\bdefault_server\b/{h;s/^(\s*listen\s+)(\S+).*/\1\2 quic reuseport;/;G}' "$conf"

	# Keep the change only if nginx still accepts the configuration. The admin
	# may already set "reuseport" for this address in a custom config, and a
	# second one is a "duplicate listen options" error that keeps nginx from
	# starting; any other failure must not be left behind either.
	if ! nginx -t > /dev/null 2>&1; then
		cat "$backup" > "$conf"
	fi
	rm -f "$backup"
}

# Per-IP nginx config of a listen address ("192.0.2.1" or "[2001:db8::1]")
get_nginx_ip_conf() {
	local ip="${1#[}"
	echo "/etc/nginx/conf.d/${ip%]}.conf"
}

# A listen address ("192.0.2.1" or "[2001:db8::1]") as an extended regex
get_listen_address_regex() {
	sed 's/[].[]/\\&/g' <<< "$1"
}

# Remove "reuseport" from the QUIC listeners of a domain config when the per-IP
# config already sets it, so custom templates that still carry it can't produce
# a duplicate listen option and break nginx.
# $1 = config, $2... = IPv4 and IPv6 addresses of the domain (empty ones are skipped)
process_quic_reuseport_domain() {
	local conf="$1" ip address ip_conf
	shift
	[ -f "$conf" ] || return 0
	for ip in "$@"; do
		ip="${ip#[}"
		ip="${ip%]}"
		[ -n "$ip" ] || continue
		ip_conf="/etc/nginx/conf.d/$ip.conf"
		[ -f "$ip_conf" ] || continue
		grep -qE '^\s*listen\s+\S+\s+quic\s+reuseport\b' "$ip_conf" || continue
		address="$ip"
		[[ "$ip" == *:* ]] && address="[$ip]"
		sed -i -E "s/^(\s*listen\s+$(get_listen_address_regex "$address"):[0-9]+\s+quic)\s+reuseport\b/\1/" "$conf"
	done
}

# Remove a generated nginx.ssl.conf_http3, unless the admin wrote it by hand
delete_http3_config() {
	if grep -qsF '# Generated by Hestia Control Panel (SSL_HTTP3)' "$1"; then
		rm -f "$1"
	fi
}

# Remove nginx.ssl.conf_http3 of a web domain
delete_web_http3_config() {
	delete_http3_config "$HOMEDIR/$1/conf/web/$2/nginx.ssl.conf_http3"
}

# Remove nginx.ssl.conf_http3 of the webmail of a mail domain
delete_mail_http3_config() {
	delete_http3_config "$HOMEDIR/$1/conf/mail/$2/nginx.ssl.conf_http3"
}

# Print "address port" of the first SSL listener of a rendered nginx config.
# Fails when there is none, or it has no address ("listen 443 ssl;").
get_nginx_ssl_listen() {
	local listen address port
	listen=$(grep -m1 -oE '^\s*listen\s+[^ ;]+\s[^;]*\bssl\b' "$1" 2> /dev/null | awk '{print $2}')
	[[ "$listen" == *:* ]] || return 1
	address="${listen%:*}"
	port="${listen##*:}"
	if [ -z "$address" ] || ! [[ "$port" =~ ^[0-9]+$ ]]; then
		return 1
	fi
	echo "$address $port"
}

# Print "address port" of every SSL listener with an address of a rendered
# nginx config, once each: the IPv4 one and, on dual-stack, the [IPv6] one.
get_nginx_ssl_listens() {
	local listen address port
	grep -oE '^\s*listen\s+[^ ;]+\s[^;]*\bssl\b' "$1" 2> /dev/null | awk '{print $2}' | awk '!seen[$0]++' \
		| while read -r listen; do
			[[ "$listen" == *:* ]] || continue
			address="${listen%:*}"
			port="${listen##*:}"
			if [ -n "$address" ] && [[ "$port" =~ ^[0-9]+$ ]]; then
				echo "$address $port"
			fi
		done
}

# Write an nginx.ssl.conf_http3: a QUIC listener next to each SSL listener of
# the template (IPv4 and IPv6), and the Alt-Svc header that tells browsers
# about it. All SSL templates (except "suspended") include nginx.ssl.conf_*.
# $1 = SSL_HTTP3 value, $2 = user, $3 = rendered nginx SSL config, $4 = file to write
write_http3_config() {
	local http3="$1" user="$2" sconf="$3" http3conf="$4" address port listens='' alt_port=''

	delete_http3_config "$http3conf"
	if [ "$http3" != 'yes' ] || [ ! -f "$sconf" ] || ! is_nginx_http3_supported; then
		return 0
	fi
	# A file with this name that Hestia did not write belongs to the admin
	[ -e "$http3conf" ] && return 0

	while read -r address port; do
		is_quic_port_free "$address" "$port" || continue

		# Keep each QUIC connection on one nginx worker
		process_quic_reuseport_ip "$(get_nginx_ip_conf "$address")"

		# Templates with their own QUIC listener (custom ones, or the wordpress-http3
		# templates of older installs) and custom nginx.ssl.conf_* files already
		# serve HTTP/3; a second "listen ... quic" in the same server is an error
		if grep -qsE "^\s*listen\s+$(get_listen_address_regex "$address"):${port}\s+quic\b" "$sconf" "$sconf"_*; then
			continue
		fi
		listens="${listens}listen $address:$port quic;"$'\n'
		alt_port="${alt_port:-$port}"
	done < <(get_nginx_ssl_listens "$sconf")
	[ -n "$listens" ] || return 0

	{
		echo "# Generated by Hestia Control Panel (SSL_HTTP3), do not edit"
		printf '%s' "$listens"
		echo "add_header Alt-Svc 'h3=\":$alt_port\"; ma=86400' always;"
	} > "$http3conf"
	chown root:"$user" "$http3conf"
	chmod 640 "$http3conf"
}

# Value of SSL_HTTP3 of a domain in web.conf or mail.conf
get_http3_value() {
	grep -F "DOMAIN='$3' " "$HESTIA/data/users/$2/$1.conf" 2> /dev/null \
		| grep -o "SSL_HTTP3='[a-z]*'" | cut -d \' -f 2
}

# Write nginx.ssl.conf_http3 of a web domain with SSL_HTTP3='yes'.
# $3 is the rendered nginx SSL config of the domain.
write_web_http3_config() {
	write_http3_config "$(get_http3_value web "$1" "$2")" "$1" "$3" \
		"$HOMEDIR/$1/conf/web/$2/nginx.ssl.conf_http3"
}

# Write nginx.ssl.conf_http3 of the webmail of a mail domain with
# SSL_HTTP3='yes'. $3 is the rendered nginx SSL webmail config.
write_mail_http3_config() {
	write_http3_config "$(get_http3_value mail "$1" "$2")" "$1" "$3" \
		"$HOMEDIR/$1/conf/mail/$2/nginx.ssl.conf_http3"
}

# Is there an ACCEPT rule for UDP on a port in a firewall rules file?
is_udp_port_accepted() {
	grep "ACTION='ACCEPT'" "$1" | grep "PROTOCOL='UDP'" \
		| grep -qE "PORT='([^']*,)?$2(,[^']*)?'"
}

# Make sure the firewall lets HTTP/3 (UDP) through on the HTTPS port, in the
# IPv6 firewall too when it is enabled (rules6.conf)
add_http3_firewall_rule() {
	local port="${1:-443}" rules="$HESTIA/data/firewall/rules.conf" rules6="$HESTIA/data/firewall/rules6.conf"
	[ -n "$FIREWALL_SYSTEM" ] || return 0
	if [ -f "$rules" ] && ! is_udp_port_accepted "$rules" "$port"; then
		$BIN/v-add-firewall-rule 'ACCEPT' '0.0.0.0/0' "$port" 'UDP' 'HTTP3' > /dev/null
	fi
	if [ -f "$rules6" ] && ! is_udp_port_accepted "$rules6" "$port"; then
		$BIN/v-add-firewall-rule-ipv6 'ACCEPT' '::/0' "$port" 'UDP' 'HTTP3' > /dev/null
	fi
}

# Open UDP on the HTTPS port of a web domain or webmail with SSL_HTTP3='yes',
# so a rebuild brings the firewall rule back if it was deleted.
# $1 = web|mail, $2 = user, $3 = domain, $4 = rendered nginx SSL config
open_http3_firewall_port() {
	local address port
	[ "$(get_http3_value "$1" "$2" "$3")" = 'yes' ] || return 0
	is_nginx_http3_supported || return 0
	read -r address port < <(get_nginx_ssl_listen "$4") || return 0
	add_http3_firewall_rule "$port"
}

# List the mailboxes with an MD5 password hash.
# Usage: list_md5_mail_accounts [USER DOMAIN...], all mailboxes without arguments
# Reads the mail configuration, as /etc/exim4/domains/*/passwd does not have the
# hash of suspended accounts. Passwords imported from another panel can have an
# MD5 hash ($1$) labeled as {SHA512-CRYPT}
list_md5_mail_accounts() {
	[ "$#" -gt 0 ] || set -- '*' '*'
	local user="$1" domain
	shift
	for domain in "$@"; do
		grep -HsE " MD5='(\{MD5(-CRYPT)?\}|(\{[^}']*\})?\\\$1\\\$)" "$HESTIA"/data/users/$user/mail/$domain.conf
	done | sed -nE "s|^.*/mail/([^/]+)\.conf:ACCOUNT='([^'<>&[:cntrl:]]+)'.*|\2@\1|p"
}

# Restore the autoreply messages of the mail domain $domain, after its accounts.
# Older backups don't have the copy of the panel, only the files used by Exim.
# Usage: restore_mail_autoreplies BACKUP_HESTIA_DIR BACKUP_CONF_DIR
restore_mail_autoreplies() {
	local account accounts msg
	local conf="$HOMEDIR/$user/conf/mail/$domain"
	accounts=$(search_objects "mail/$domain" 'AUTOREPLY' 'yes' 'ACCOUNT')

	# Exim answers as long as the file exists, also when the autoreply was off in the backup
	for msg in "$conf/"autoreply.*.msg; do
		account="${msg##*/autoreply.}"
		account="${account%.msg}"
		if ! grep -qxF -- "$account" <<< "$accounts"; then
			rm -f "$msg" "$USER_DATA/mail/$account@$domain.msg"
		fi
	done

	for account in $accounts; do
		# The names and files come from the backup, never leave its directory
		if [[ "$account" == */* ]]; then
			continue
		fi
		for msg in "$1/$account@$domain.msg" "$2/autoreply.$account.msg"; do
			if [ ! -f "$msg" ] || [ -L "$msg" ] || [ -L "${msg%/*}" ]; then
				continue
			fi
			mkdir -p "$conf"
			cp -f "$msg" "$conf/autoreply.$account.msg"
			cp -f "$msg" "$USER_DATA/mail/$account@$domain.msg"
			chmod 660 "$USER_DATA/mail/$account@$domain.msg"
			break
		done
	done
}

# Warn about mailboxes with an MD5 password hash. For the restored domains of a user,
# the administrator also gets a notification in the panel
# Usage: warn_md5_mail_accounts [USER DOMAIN...]
warn_md5_mail_accounts() {
	local accounts notice more
	local text="Change these passwords. Dovecot 2.4 (Debian 13 and Ubuntu 26.04) refuses them by default, so these mailboxes may not be able to log in there."
	local url="https://hestiacp.com/docs/server-administration/email.html#mailboxes-with-an-old-md5-password"

	accounts=$(list_md5_mail_accounts "$@")
	[ -n "$accounts" ] || return 0

	echo "[ ! ] Warning: these mailboxes have a weak MD5 password hash:"
	sed 's/^/      - /' <<< "$accounts"
	echo "      $text"
	echo "      More info: $url"

	[ -n "$1" ] || return 0
	# Notifications are limited to 4000 characters
	notice=$(head -n 20 <<< "$accounts")
	more=$(($(wc -l <<< "$accounts") - 20))
	[ "$more" -le 0 ] || notice+=$'\n'"and $more more"
	"$BIN/v-add-user-notification" "$ROOT_USER" "Mailboxes with a weak password" "<p>These mailboxes have a weak MD5 password hash:</p><p><code>${notice//$'\n'/<br>}</code></p><p>$text</p><p><a href=\"$url\" target=\"_blank\">More info</a></p>" > /dev/null 2>&1
	return 0
}
