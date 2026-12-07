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
# The hestia-php postinst does the same, for when hestia-php is upgraded later
_KEX_CONF="/etc/ssh/sshd_config.d/hestia-kex.conf"
if [[ -f "$_KEX_CONF" ]] && "$HESTIA/php/bin/php" -m 2> /dev/null | grep -qx 'sodium'; then
	echo "[ * ] Removing $_KEX_CONF, hestia-php includes sodium"
	rm -f "$_KEX_CONF"
	if sshd -t &> /dev/null; then
		systemctl try-reload-or-restart ssh
	else
		echo "[ ! ] sshd configuration test failed, ssh not reloaded"
	fi
fi
