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

upgrade_config_set_value 'UPGRADE_UPDATE_WEB_TEMPLATES' 'false'
upgrade_config_set_value 'UPGRADE_UPDATE_DNS_TEMPLATES' 'false'
upgrade_config_set_value 'UPGRADE_UPDATE_MAIL_TEMPLATES' 'false'
upgrade_config_set_value 'UPGRADE_REBUILD_USERS' 'false'
upgrade_config_set_value 'UPGRADE_UPDATE_FILEMANAGER_CONFIG' 'false'

# hestia-php now includes sodium, so the File Manager can use the default KEX
# algorithms: drop the legacy diffie-hellman-group-exchange-sha256 override.
# The hestia-php postinst does the same, for when hestia-php is upgraded later.
# ssh is reloaded at the end of the upgrade by upgrade_restart_services
_KEX_CONF="/etc/ssh/sshd_config.d/hestia-kex.conf"
if [[ -f "$_KEX_CONF" ]] && "$HESTIA/php/bin/php" -m 2> /dev/null | grep -qx 'sodium'; then
	echo "[ * ] Removing $_KEX_CONF, hestia-php includes sodium"
	rm -f "$_KEX_CONF"
fi

# Ensure ProFTPD AppArmor local rules allow listing ~/web and capability chown (#6047)
if [[ "$FTP_SYSTEM" =~ proftpd ]] && [[ -e /etc/apparmor.d/proftpd || -L /etc/apparmor.d/proftpd ]]; then
	(
		source "$HESTIA/func/syshealth.sh"
		add_proftpd_apparmor_rules --restart
	) || true
fi
