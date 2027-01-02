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

# Suspending a mail domain with a non-ASCII name kept it online: Exim and Dovecot use the
# link with the punycode name, but only one with the UTF-8 name was removed, and added
# when unsuspending. Fix the links here, as suspended users are not rebuilt below.
if [ -d "/etc/$MAIL_SYSTEM/domains" ]; then
	for idn_link in "/etc/$MAIL_SYSTEM/domains"/*; do
		idn_domain="${idn_link##*/}"
		if [[ "$idn_domain" = *[![:ascii:]]* ]] && [[ "$(readlink "$idn_link")" = "$HOMEDIR"/*/conf/mail/"$idn_domain" ]]; then
			rm -f "$idn_link"
		fi
	done
	for idn_conf in "$HESTIA"/data/users/*/mail.conf; do
		[ -f "$idn_conf" ] || continue
		idn_user="$(basename "${idn_conf%/*}")"
		while IFS= read -r idn_line; do
			idn_domain="$(cut -f 2 -d \' <<< "$idn_line")"
			[[ "$idn_domain" = *[![:ascii:]]* ]] || continue
			idn_name="$(LC_ALL=C.UTF-8 idn2 --quiet "$idn_domain")"
			[ -n "$idn_name" ] || continue
			idn_link="/etc/$MAIL_SYSTEM/domains/$idn_name"
			idn_target="$HOMEDIR/$idn_user/conf/mail/$idn_domain"
			if [[ "$idn_line" = *" SUSPENDED='yes'"* ]]; then
				if [ "$(readlink "$idn_link")" = "$idn_target" ]; then
					rm -f "$idn_link"
				fi
			elif [ -d "$idn_target" ] && [ ! -e "$idn_link" ] && [ ! -L "$idn_link" ]; then
				ln -s "$idn_target" "$idn_link"
			fi
		done < "$idn_conf"
	done
	unset idn_link idn_domain idn_conf idn_user idn_line idn_name idn_target
fi

# The 1.9.0 upgrade copied the sudoers file of hestiaweb without setting its mode,
# so upgraded servers could keep 0644 and "visudo -c" reports bad permissions.
if [ -f /etc/sudoers.d/hestiaweb ]; then
	chmod 440 /etc/sudoers.d/hestiaweb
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

	# Update the OPcache isolation settings, which now also disable APCu: its memory
	# is shared by all pools of one PHP version
	for php_fpm_dir in /etc/php/*/fpm; do
		[ -d "$php_fpm_dir/conf.d" ] || continue
		cp -f "$HESTIA_INSTALL_DIR/php-fpm/99-hestia-opcache-isolation.ini" \
			"$php_fpm_dir/conf.d/99-hestia-opcache-isolation.ini"
	done
	unset php_fpm_dir
fi

# The phpMyAdmin button above the database list now logs in with access to all databases
# of the user. Allow the SSO access key to run the new commands, and reinstall the
# deployed hestia-sso.php, as it is not updated with the package.
if [ -f "$HESTIA/data/api/phpmyadmin-sso" ] \
	&& ! grep -q 'v-add-database-temp-user-all' "$HESTIA/data/api/phpmyadmin-sso"; then
	echo "[ * ] Updating phpMyAdmin SSO API permissions"
	cp -f "$HESTIA/install/common/api/phpmyadmin-sso" "$HESTIA/data/api/phpmyadmin-sso"
fi
if [ -s /usr/share/phpmyadmin/hestia-sso.php ] \
	&& ! grep -q '"__all__"' /usr/share/phpmyadmin/hestia-sso.php; then
	echo "[ * ] Reinstalling phpMyAdmin SSO to support access to all databases"
	"$BIN/v-delete-sys-pma-sso" quiet > /dev/null 2>&1
	if ! "$BIN/v-add-sys-pma-sso" quiet > /dev/null 2>&1; then
		echo "[ ! ] phpMyAdmin SSO could not be reinstalled"
		add_upgrade_message "phpMyAdmin: Single Sign-On could not be reinstalled and may be disabled.\nOnce phpMyAdmin and the API are available, run 'v-delete-sys-pma-sso' and then 'v-add-sys-pma-sso'."
	fi
fi

# With SSO to a remote database host, phpMyAdmin also looked for its configuration
# storage on that host. The phpmyadmin database and the pma user only exist on localhost.
pma_localhost_conf="/etc/phpmyadmin/conf.d/01-localhost.php"
if [ -f "$pma_localhost_conf" ] && ! grep -q "controlhost" "$pma_localhost_conf"; then
	echo "[ * ] Pinning phpMyAdmin configuration storage to localhost"
	echo "\$cfg['Servers'][\$i]['controlhost'] = 'localhost';" >> "$pma_localhost_conf"
fi
unset pma_localhost_conf

# The legacy API (admin user/password and keys from v-generate-api-key) has been
# removed: drop its setting and the old key store.
# phpMyAdmin SSO set up before access keys existed uses an old key and stops working.
if [ -s /usr/share/phpmyadmin/hestia-sso.php ] \
	&& ! grep -qP 'define\("API_KEY", "[^"]*:' /usr/share/phpmyadmin/hestia-sso.php; then
	echo "[ ! ] phpMyAdmin SSO uses a legacy API key that no longer works"
	add_upgrade_message "Warning: phpMyAdmin single sign-on uses a legacy API key, which no longer works. Disable and enable phpMyAdmin SSO in Server settings to create a new access key."
fi
for legacy_api_conf in "$HESTIA/conf/hestia.conf" "$HESTIA/conf/defaults/hestia.conf"; do
	if [ -f "$legacy_api_conf" ] && grep -q "^API=" "$legacy_api_conf"; then
		echo "[ * ] Removing the legacy API setting from $legacy_api_conf"
		sed -i "/^API=/d" "$legacy_api_conf"
	fi
done
unset legacy_api_conf
if [ -d "$HESTIA/data/keys" ]; then
	echo "[ * ] Removing legacy API keys"
	rm -rf "$HESTIA/data/keys"
fi

# MD5 and DES password hashes are no longer accepted by the panel. Users only got a
# warning when they logged in with 1.10.10 or newer, so tell the administrator who
# needs a new password. The hash of a suspended user starts with "!".
weak_hash_users=''
for weak_hash_user in $("$BIN/v-list-users" list); do
	if grep -qE "^$weak_hash_user:!*(\\\$1\\\$|[./0-9A-Za-z]{13}:)" /etc/shadow; then
		weak_hash_users="$weak_hash_users $weak_hash_user"
	fi
done
if [ -n "$weak_hash_users" ]; then
	echo "[ ! ] Users with an MD5 or DES password, they can not log in to the panel:$weak_hash_users"
	add_upgrade_message "Warning: these users have an old MD5 or DES password hash, which no longer works to log in to the panel:$weak_hash_users\n\nSet a new password for each of them with 'v-change-user-password USER PASSWORD'."
fi
unset weak_hash_user weak_hash_users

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

# Start sending forwarded mail through the SMTP relay
# Mail forwarded by a mail account or catchall started at the dnslookup router, after
# the SMTP relay routers, so it was always delivered directly. Start at the relay routers
# (without a relay they still pass the mail on to dnslookup) and look up the relay by the
# domain that forwards the mail, as the sender is usually an external address.
fix_exim_forward_smtp_relay() {
	local _xfr_conf="${1:-/etc/exim4/exim4.conf.template}"
	local _xfr_old _xfr_domain _xfr_srs='no' _xfr_new _xfr_status=0

	_xfr_old='RELAY_SENDER_DOMAIN = ${if eq{$sender_address_domain}{}{${extract{2}{@}{$authenticated_id}}}{$sender_address_domain}}'
	_xfr_domain='RELAY_SENDER_DOMAIN = ${if and{{!eq{$original_domain}{}}{!eq{$local_part@$domain}{$original_local_part@$original_domain}}}{$original_domain}{${if eq{$sender_address_domain}{}{${extract{2}{@}{$authenticated_id}}}{$sender_address_domain}}}}'

	# Already applied: stay silent
	if [ ! -f "$_xfr_conf" ] || grep -qxF "$_xfr_domain" "$_xfr_conf"; then
		return 0
	fi

	# Exim 4.95 and newer rewrite the envelope sender of forwarded mail (SRS)
	if grep -q '^remote_forwarded_smtp:' "$_xfr_conf"; then
		_xfr_srs='yes'
	fi

	_xfr_new=$(mktemp) || return 1

	# Change all of the default lines or none: awk exits with 3 when one of them is missing
	# or was customized. redirect_router may already point to the relay router, as that
	# is a known workaround. The values go through ENVIRON to keep backslashes.
	OLD="$_xfr_old" NEW="$_xfr_domain" SRS="$_xfr_srs" awk '
		function forwarded_transport(name) {
			print name ":"
			print "  driver = smtp"
			print "  hosts_require_auth = $host_address"
			print "  hosts_require_tls = $host_address"
		}
		BEGIN { srs = (ENVIRON["SRS"] == "yes") }
		/^[A-Za-z0-9_]+:[ \t]*$/ {
			section = $1
			if (section ~ /^smtp_relay_forwarded_(null_)?smtp:$/) custom = 1
		}
		section == "smtp_relay_smtp:" { relay_transport = relay_transport $0 "\n" }
		$0 == ENVIRON["OLD"] { print ENVIRON["NEW"]; domain++; next }
		section ~ /^(aliases|catchall):$/ && /^[ \t]*redirect_router[ \t]*=/ {
			if ($3 != "dnslookup" && $3 != "send_via_unauthenticated_smtp_relay") custom = 1
			print "  redirect_router = send_via_unauthenticated_smtp_relay"
			redirect[section]++
			next
		}
		section == "send_via_unauthenticated_smtp_relay:" && /^[ \t]*transport[ \t]*=/ {
			if ($0 != "  transport = remote_smtp") custom = 1
			if (srs) {
				print "  # forwarded mail needs a rewritten envelope sender (SRS), use an alternate transport"
				print "  transport = ${if or {{eq {$local_part@$domain} {$original_local_part@$original_domain}} \\"
				print "                       {eq {$sender_address} {}}} \\"
				print "                      {remote_smtp} {remote_forwarded_smtp}}"
			} else print
			unauthenticated++
			next
		}
		section == "send_via_smtp_relay:" && /^[ \t]*transport[ \t]*=/ {
			if ($0 != "  transport = smtp_relay_smtp") custom = 1
			if (srs) print "  # forwarded mail needs a rewritten envelope sender (SRS), use an alternate transport"
			else print "  # forwarded mail uses the login of the domain that forwards it, use an alternate transport"
			print "  transport = ${if eq {$local_part@$domain} \\"
			print "                      {$original_local_part@$original_domain} \\"
			if (srs) {
				print "                      {smtp_relay_smtp} \\"
				print "                      {${if eq {$sender_address} {} {smtp_relay_forwarded_null_smtp} {smtp_relay_forwarded_smtp}}}}"
			} else print "                      {smtp_relay_smtp} {smtp_relay_forwarded_smtp}}"
			authenticated++
			next
		}
		section == "remote_forwarded_smtp:" && $0 == "  return_path = ${srs_encode {SRS_SECRET} {$return_path} {$original_domain}}" { return_path++ }
		{ print }
		section == "smtp_relay_smtp:" && /^[ \t]*$/ && !added {
			forwarded_transport("smtp_relay_forwarded_smtp")
			print "  # one recipient per connection, so the login of the forwarding domain is used"
			print "  max_rcpt = 1"
			print "  connection_max_messages = 1"
			if (srs) {
				print "  # modify the envelope from, for mails that we forward"
				print "  return_path = ${srs_encode {SRS_SECRET} {$return_path} {$original_domain}}"
				print ""
				print "# bounces have no envelope sender to rewrite, srs_encode fails on them in Exim 4.95"
				forwarded_transport("smtp_relay_forwarded_null_smtp")
				print "  max_rcpt = 1"
				print "  connection_max_messages = 1"
			}
			print ""
			added = 1
		}
		END {
			if (custom || domain != 1 || redirect["aliases:"] != 1 || redirect["catchall:"] != 1 \
				|| unauthenticated != 1 || authenticated != 1 || added != 1 \
				|| (srs && return_path != 1) \
				|| relay_transport !~ /^smtp_relay_smtp:\n  driver = smtp\n  hosts_require_auth = \$host_address\n  hosts_require_tls = \$host_address\n[ \t\n]*$/) exit 3
		}
	' "$_xfr_conf" > "$_xfr_new" || _xfr_status=$?
	if [ "$_xfr_status" -eq 3 ]; then
		rm -f "$_xfr_new"
		echo "[ ! ] The Exim configuration is customized, not changing how forwarded mail uses the SMTP relay"
		return 0
	elif [ "$_xfr_status" -ne 0 ]; then
		rm -f "$_xfr_new"
		echo "[ ! ] The Exim configuration could not be updated, nothing was changed"
		return 1
	fi

	echo "[ * ] Sending forwarded mail through the SMTP relay in Exim"

	# Check the new configuration before using it
	if ! exim4 -C "$_xfr_new" -bV > /dev/null 2>&1; then
		rm -f "$_xfr_new"
		echo "[ ! ] Exim does not accept the new SMTP relay configuration, nothing was changed"
		return 1
	fi

	# Keeps a copy in exim4.conf.template.vst.back and puts it back if Exim
	# fails to restart
	if ! "$BIN/v-change-sys-service-config" "$_xfr_new" exim4 yes > /dev/null 2>&1; then
		rm -f "$_xfr_new"
		echo "[ ! ] The new SMTP relay configuration for Exim could not be installed, the previous configuration was kept"
		"$BIN/v-restart-service" exim4 > /dev/null 2>&1
		return 1
	fi
	rm -f "$_xfr_new"
	return 0
}

if [ "$MAIL_SYSTEM" = "exim4" ] && ! fix_exim_forward_smtp_relay; then
	add_upgrade_message "Exim could not be updated to send forwarded mail through the SMTP relay. Forwarded mail is still delivered directly, as before. Check the upgrade log for details."
fi
unset -f fix_exim_forward_smtp_relay 2> /dev/null || true
