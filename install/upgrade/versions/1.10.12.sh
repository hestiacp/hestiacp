#!/bin/bash

# Hestia Control Panel upgrade script for target version 1.10.12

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
upgrade_config_set_value 'UPGRADE_UPDATE_FILEMANAGER_CONFIG' 'false'
upgrade_config_set_value 'UPGRADE_UPDATE_MAIL_TEMPLATES' 'false'
upgrade_config_set_value 'UPGRADE_REBUILD_USERS' 'true'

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

	# Update the OPcache isolation settings, which now also disable APCu: its memory
	# is shared by all pools of one PHP version
	for php_fpm_dir in /etc/php/*/fpm; do
		[ -d "$php_fpm_dir/conf.d" ] || continue
		cp -f "$HESTIA_INSTALL_DIR/php-fpm/99-hestia-opcache-isolation.ini" \
			"$php_fpm_dir/conf.d/99-hestia-opcache-isolation.ini"
	done
	unset php_fpm_dir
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

# The 1.9.0 upgrade copied the sudoers file of hestiaweb without setting its mode,
# so upgraded servers could keep 0644 and "visudo -c" reports bad permissions.
if [ -f /etc/sudoers.d/hestiaweb ]; then
	chmod 440 /etc/sudoers.d/hestiaweb
fi
