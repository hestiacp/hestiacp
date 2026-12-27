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
