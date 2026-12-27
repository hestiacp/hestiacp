#!/bin/bash

# Hestia Control Panel upgrade script for target version 1.11.0

#######################################################################################
#######                      Place additional commands below.                   #######
#######################################################################################
####### upgrade_config_set_value only accepts true or false.                    #######
#######                                                                         #######
####### Pass through information to the end user in case of a issue or problem  #######
#######                                                                         #######
####### Use add_upgrade_message "My message here" to include a message          #######
####### in the upgrade notification email. Example:                             #######
#######                                                                         #######
####### add_upgrade_message "My message here"                                   #######
#######                                                                         #######
####### You can use \n within the string to create new lines.                   #######
#######################################################################################

upgrade_config_set_value 'UPGRADE_UPDATE_WEB_TEMPLATES' 'true'
upgrade_config_set_value 'UPGRADE_UPDATE_DNS_TEMPLATES' 'false'
upgrade_config_set_value 'UPGRADE_UPDATE_MAIL_TEMPLATES' 'false'
upgrade_config_set_value 'UPGRADE_REBUILD_USERS' 'true'
upgrade_config_set_value 'UPGRADE_UPDATE_FILEMANAGER_CONFIG' 'false'

# HTTP/3 (QUIC): set "reuseport" once per IP in /etc/nginx/conf.d/<ip>.conf instead of in
# the first domain config on that IP. Before, the option disappeared whenever that domain
# was deleted, suspended or moved to another template, and nginx workers then dropped
# QUIC packets meant for each other, so HTTP/3 page loads stalled.
if { [ "$WEB_SYSTEM" = "nginx" ] || [ "$PROXY_SYSTEM" = "nginx" ]; } \
	&& nginx -V 2>&1 | grep -q 'http_v3_module'; then
	echo "[ * ] Moving HTTP/3 (QUIC) reuseport option to the nginx IP configuration"
	# shellcheck source=/usr/local/hestia/func/domain.sh
	source $HESTIA/func/domain.sh

	quic_bak_dir="$(mktemp -d)"
	quic_changed=()
	quic_keep_hooks='no'
	for ip_conf in "$HESTIA"/data/ips/*; do
		ip="$(basename "$ip_conf")"
		ip_conf="/etc/nginx/conf.d/$ip.conf"
		[ -f "$ip_conf" ] || continue
		ip_re="$ip"
		[[ "$ip" == *:* ]] && ip_re="[$ip]"
		ip_re="$(get_listen_address_regex "$ip_re")"
		quic_first="${#quic_changed[@]}"
		for conf in "$ip_conf" $(grep -lsE "^\s*listen\s+${ip_re}:[0-9]+\s+quic\s+reuseport\b" "$HOMEDIR"/*/conf/web/*/nginx.ssl.conf); do
			cp -p "$conf" "$quic_bak_dir/${#quic_changed[@]}"
			quic_changed+=("$conf")
			if [ "$conf" != "$ip_conf" ]; then
				sed -i -E "s/^(\s*listen\s+${ip_re}:[0-9]+\s+quic)\s+reuseport\b/\1/" "$conf"
			fi
		done
		process_quic_reuseport_ip "$ip_conf"
		# The IP config did not get the option: leave it in the domain config
		if ! grep -qE '^\s*listen\s+\S+\s+quic\s+reuseport\b' "$ip_conf"; then
			for ((i = quic_first; i < ${#quic_changed[@]}; i++)); do
				cp -p "$quic_bak_dir/$i" "${quic_changed[$i]}"
			done
			# Keep the old hooks while no other nginx config sets it for this IP
			# (a custom file in /etc/nginx; domain configs are linked from conf.d/domains)
			if ! grep -rqsE --exclude-dir=domains "^\s*listen\s+${ip_re}:[0-9]+\s+quic\s+reuseport\b" /etc/nginx/; then
				quic_keep_hooks='yes'
			fi
		fi
	done

	if nginx -t > /dev/null 2>&1; then
		# Remove the old per-template hooks that added reuseport to a single domain,
		# once every IP has the option outside the domain configs
		if [ "$quic_keep_hooks" = 'no' ]; then
			for conf in wordpress-http3 wordpress-disable-xmlrpc-http3 wordpress_mu_subdir-http3; do
				conf="$HESTIA/data/templates/web/nginx/php-fpm/$conf.sh"
				if grep -qs 'quic reuseport' "$conf"; then
					rm -f "$conf"
				fi
			done
		else
			echo "[ ! ] Not every IP got the HTTP/3 reuseport option, keeping the old template hooks"
		fi
		# Reload only when a configuration was actually changed
		for i in "${!quic_changed[@]}"; do
			if ! cmp -s "$quic_bak_dir/$i" "${quic_changed[$i]}"; then
				systemctl reload nginx
				break
			fi
		done
	else
		echo "[ ! ] nginx configuration test failed, restoring previous HTTP/3 configuration"
		for i in "${!quic_changed[@]}"; do
			cp -p "$quic_bak_dir/$i" "${quic_changed[$i]}"
		done
		add_upgrade_message "HTTP/3: the QUIC reuseport option could not be moved to /etc/nginx/conf.d/<ip>.conf because the nginx configuration test failed. Your previous configuration was restored. Run 'nginx -t' for details."
	fi
	rm -rf "$quic_bak_dir"
	unset ip ip_re ip_conf conf quic_bak_dir quic_changed quic_first quic_keep_hooks i
fi

# HTTP/3 (QUIC) runs over UDP, but the firewall only opened TCP 443. Servers that
# already serve HTTP/3 (for example with the wordpress-http3 templates) had their
# QUIC packets dropped, so browsers showed QUIC errors before falling back to
# HTTP/2. Open UDP 443 when nginx serves HTTP/3 on any domain.
if [ -n "$FIREWALL_SYSTEM" ] && [ "$FIREWALL_SYSTEM" != "no" ] \
	&& nginx -V 2>&1 | grep -q 'http_v3_module' \
	&& grep -lsE '^\s*listen\s+\S+\s+quic\b' "$HOMEDIR"/*/conf/web/*/nginx.ssl.conf* > /dev/null; then
	# shellcheck source=/usr/local/hestia/func/domain.sh
	source $HESTIA/func/domain.sh
	echo "[ * ] Opening UDP port 443 in the firewall for HTTP/3"
	add_http3_firewall_rule 443
fi

# hestia-php now includes sodium, so the File Manager can use the default KEX
# algorithms: drop the legacy diffie-hellman-group-exchange-sha256 override.
# The hestia-php postinst does the same, for when hestia-php is upgraded later.
# ssh is reloaded at the end of the upgrade by upgrade_restart_services
_KEX_CONF="/etc/ssh/sshd_config.d/hestia-kex.conf"
if [[ -f "$_KEX_CONF" ]] && "$HESTIA/php/bin/php" -m 2> /dev/null | grep -qx 'sodium'; then
	echo "[ * ] Removing $_KEX_CONF, hestia-php includes sodium"
	rm -f "$_KEX_CONF"
fi

# v-add-fastcgi-cache created the FastCGI cache directory of each domain with
# mode 0640, so nginx could not use it and the domain returned HTTP 500 after a
# rebuild until nginx was reloaded.
if [ -d /var/cache/nginx/micro ]; then
	echo "[ * ] Fixing permissions of FastCGI cache directories"
	find /var/cache/nginx/micro -mindepth 1 -maxdepth 1 -type d -exec chmod 700 {} +
fi

# Suspended users could still log in with an SSH key, and users suspended with
# Hestia 1.10.4 or older were not always locked. Lock them, unless the policy allows it.
for suspended_conf in $(grep -ls "^SUSPENDED='yes'" "$HESTIA"/data/users/*/user.conf); do
	suspended_user="$(basename "$(dirname "$suspended_conf")")"
	lock_user_login "$suspended_user" || echo "[ ! ] The login of the suspended user $suspended_user could not be locked"
done
unset suspended_conf suspended_user

# The 1.10.11 upgrade gave smtp_relay.conf of every mail domain to root:mail 640.
# The smtp transport reads it as the exim user without its supplementary groups,
# so relayed mail was deferred with "Permission denied". Give it back to the exim
# user.
if [ -n "$MAIL_SYSTEM" ]; then
	# shellcheck source=/usr/local/hestia/func/domain.sh
	source "$HESTIA/func/domain.sh"
	for smtp_relay_user in $("$BIN/v-list-users" list); do
		[ -f "$HESTIA/data/users/$smtp_relay_user/mail.conf" ] || continue
		for smtp_relay_domain in $(grep -o "^DOMAIN='[^']*'" "$HESTIA/data/users/$smtp_relay_user/mail.conf" | cut -f 2 -d \'); do
			[ -f "$HOMEDIR/$smtp_relay_user/conf/mail/$smtp_relay_domain/smtp_relay.conf" ] || continue
			(
				user="$smtp_relay_user"
				domain="$smtp_relay_domain"
				set_mail_domain_conf_permissions
			) || true
		done
	done
fi

# Update the www pool (phpMyAdmin, phpPgAdmin, webmail): its session folder only works
# with the "files" session handler, so do not use another one set in the global php.ini.
# PHP-FPM is restarted at the end of the upgrade by upgrade_restart_services
if [ "$WEB_BACKEND" = "php-fpm" ]; then
	for www_conf in /etc/php/*/fpm/pool.d/www.conf; do
		[ -f "$www_conf" ] || continue
		echo "[ * ] Updating $www_conf"
		cp -f "$HESTIA_INSTALL_DIR/php-fpm/www.conf" "$www_conf"
	done
	unset www_conf
fi

# Web domain applications (Node.js, Python): packages have a new limit, WEB_APPS.
# Existing packages and users start with 0, so no user gets the feature before the
# administrator allows it.
echo "[ * ] Adding the web app limit to packages and users"
for web_apps_conf in "$HESTIA"/data/packages/*.pkg "$HESTIA"/data/users/*/user.conf; do
	[ -f "$web_apps_conf" ] || continue
	grep -q '^WEB_APPS=' "$web_apps_conf" && continue
	if grep -q '^WEB_ALIASES=' "$web_apps_conf"; then
		sed -i "/^WEB_ALIASES=/a WEB_APPS='0'" "$web_apps_conf"
	else
		echo "WEB_APPS='0'" >> "$web_apps_conf"
	fi
done
unset web_apps_conf
add_upgrade_message "Web apps: web domains can now run Node.js, Python and other applications. The feature is off for existing packages. To allow it, set the Web Apps limit in the package settings."

# Ensure ProFTPD AppArmor local rules allow listing ~/web and capability chown (#6047)
if [[ "$FTP_SYSTEM" =~ proftpd ]] && [ -f /etc/apparmor.d/proftpd ]; then
	(
		source "$HESTIA/func/syshealth.sh"
		add_proftpd_apparmor_rules --restart
	) || true
fi

# With nginx as proxy in front of Apache, the suspended templates logged to
# /var/log/nginx/domains instead of the web server's folder, and those logs stayed
# there when the domain was deleted. Domains of suspended users are not rebuilt at the
# end of the upgrade, so change the path in their existing configs, then remove the old
# logs. Only web domains have a .bytes file, so webmail logs in the same folder are
# kept, and so are logs another config still uses (a custom template for example).
if [ "$PROXY_SYSTEM" = "nginx" ] && [ "$WEB_SYSTEM" = "apache2" ]; then
	echo "[ * ] Removing old logs of suspended web domains"
	grep -rlsZF --include='nginx*.conf' "$HESTIA/data/templates/web/suspend" "$HOMEDIR"/*/conf/web \
		| xargs -0r sed -i 's|/var/log/nginx/domains/|/var/log/apache2/domains/|'
	proxy_logs_used="$(grep -rahosE "/var/log/nginx/domains/[^[:space:];\"']+" /etc/nginx "$HOMEDIR"/*/conf)"
	for proxy_bytes in /var/log/nginx/domains/*.bytes; do
		[ -f "$proxy_bytes" ] || continue
		for proxy_log in "${proxy_bytes%.bytes}".{bytes,log,error.log}; do
			if ! grep -qxF "$proxy_log" <<< "$proxy_logs_used"; then
				rm -f "$proxy_log" "$proxy_log"[.-]*
			fi
		done
	done
	unset proxy_bytes proxy_log proxy_logs_used
fi
