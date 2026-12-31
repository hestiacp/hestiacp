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

upgrade_config_set_value 'UPGRADE_UPDATE_WEB_TEMPLATES' 'false'
upgrade_config_set_value 'UPGRADE_UPDATE_DNS_TEMPLATES' 'false'
upgrade_config_set_value 'UPGRADE_UPDATE_FILEMANAGER_CONFIG' 'false'
upgrade_config_set_value 'UPGRADE_UPDATE_MAIL_TEMPLATES' 'false'
upgrade_config_set_value 'UPGRADE_REBUILD_USERS' 'false'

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
