#!/usr/bin/env bash

# Shared by test.bats and web_domains.bats

# Request a web domain over HTTP, and HTTPS if it has SSL, and check that the
# response contains a text.
# Arguments: USER DOMAIN TEXT [PATH]
function validate_web_domain() {
	local user=$1
	local domain=$2
	local webproof=$3
	local webpath=${4}

	refute [ -z "$user" ]
	refute [ -z "$domain" ]
	refute [ -z "$webproof" ]

	source $HESTIA/func/ip.sh

	run v-list-web-domain $user $domain
	assert_success

	USER_DATA=$HESTIA/data/users/$user
	local domain_ip=$(get_object_value 'web' 'DOMAIN' "$domain" '$IP')
	SSL=$(get_object_value 'web' 'DOMAIN' "$domain" '$SSL')
	domain_ip=$(get_real_ip "$domain_ip")

	if [ ! -z $webpath ]; then
		domain_docroot=$(get_object_value 'web' 'DOMAIN' "$domain" '$CUSTOM_DOCROOT')
		if [ -n "$domain_docroot" ] && [ -d "$domain_docroot" ]; then
			assert_file_exist "${domain_docroot}/${webpath}"
		else
			assert_file_exist "${HOMEDIR}/${user}/web/${domain}/public_html/${webpath}"
		fi
	fi

	# Test HTTP
	# Curl hates UTF domains so convert them to ascci.
	domain_idn=$(idn2 $domain)
	run curl --location --silent --show-error --insecure --resolve "${domain_idn}:80:${domain_ip}" "http://${domain_idn}/${webpath}"
	if [ "$status" -ne 0 ] || [[ "$output" != *"$webproof"* ]]; then
		echo "# ==== validate_web_domain diagnostics: $domain ($domain_ip) ===="
		echo "# apachectl configtest:"
		apachectl configtest
		echo "# nginx -t:"
		nginx -t
		echo "# apache2 error log (last 40 lines):"
		tail -n 40 "/var/log/apache2/domains/${domain}.error.log" 2>&1
		echo "# generated apache vhost:"
		cat "$HOMEDIR/$user/conf/web/$domain/apache2.conf" 2>&1
		echo "# generated nginx vhost:"
		cat "$HOMEDIR/$user/conf/web/$domain/nginx.conf" 2>&1
		echo "# listening sockets:"
		ss -tlnp
		php_ver=$(v-list-sys-php plain 2> /dev/null | head -n1)
		echo "# php${php_ver}-fpm systemd status:"
		systemctl status "php${php_ver}-fpm" --no-pager -l
		echo "# php${php_ver}-fpm journal (last 60 lines):"
		journalctl -u "php${php_ver}-fpm" --no-pager -n 60
		echo "# php-fpm socket directory (/run/php):"
		ls -la /run/php/
		echo "# pool config for this domain:"
		cat "/etc/php/${php_ver}/fpm/pool.d/${domain}.conf" 2>&1
		echo "# ==== end diagnostics ===="
	fi
	assert_success
	assert_output --partial "$webproof"

	# Test HTTPS
	if [ "$SSL" = "yes" ]; then
		run v-list-web-domain-ssl $user $domain
		assert_success

		run curl --location --silent --show-error --insecure --resolve "${domain_idn}:443:${domain_ip}" "https://${domain_idn}/${webpath}"
		assert_success
		assert_output --partial "$webproof"
	fi
}
