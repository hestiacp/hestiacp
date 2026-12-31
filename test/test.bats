#!/usr/bin/env bats

if [ "${PATH#*/usr/local/hestia/bin*}" = "$PATH" ]; then
    . /etc/profile.d/hestia.sh
fi

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'
load 'test_helper/bats-file/load'


function random() {
    head /dev/urandom | tr -dc 0-9 | head -c$1
}

function setup() {
    # echo "# Setup_file" > &3
    if [ $BATS_TEST_NUMBER = 1 ]; then
        echo 'user=test-5285' > /tmp/hestia-test-env.sh
        echo 'user2=test-5286' >> /tmp/hestia-test-env.sh
        echo 'userbk=testbk-5285' >> /tmp/hestia-test-env.sh
        echo 'userpass1=test-5285' >> /tmp/hestia-test-env.sh
        echo 'userpass2=t3st-p4ssw0rd' >> /tmp/hestia-test-env.sh
        echo 'HESTIA=/usr/local/hestia' >> /tmp/hestia-test-env.sh
        echo 'domain=test-5285.hestiacp.com' >> /tmp/hestia-test-env.sh
        echo 'domainuk=test-5285.hestiacp.com.uk' >> /tmp/hestia-test-env.sh
        echo 'rootdomain=testhestiacp.com' >> /tmp/hestia-test-env.sh
        echo 'subdomain=cdn.testhestiacp.com' >> /tmp/hestia-test-env.sh
        echo 'database=test-5285_database' >> /tmp/hestia-test-env.sh
        echo 'dbuser=test-5285_dbuser' >> /tmp/hestia-test-env.sh
        echo 'pguser=test5290' >> /tmp/hestia-test-env.sh
        echo 'pgdatabase=test5290_database' >> /tmp/hestia-test-env.sh
        echo 'pgdbuser=test5290_dbuser' >> /tmp/hestia-test-env.sh
    fi

    source /tmp/hestia-test-env.sh
    source $HESTIA/func/main.sh
    source $HESTIA/conf/hestia.conf
    source $HESTIA/func/ip.sh
}

# Create the same relative path $fs_sub in /tmp and in the home folder of $user,
# to detect v-*-fs-* commands that resolve a relative path against the wrong
# folder (#6058). teardown removes both.
function fs_relative_setup() {
    fs_tmp=$(mktemp -d /tmp/hestia-fs-XXXXXX)
    fs_sub=$(basename "$fs_tmp")
    fs_home="$HOMEDIR/$user/$fs_sub"

    mkdir "$fs_tmp/dir" "$fs_home" "$fs_home/dir"
    echo 'from tmp' | tee "$fs_tmp/x" > "$fs_tmp/dir/f"
    echo 'from home' | tee "$fs_home/x" > "$fs_home/dir/f"
    chmod 644 "$fs_tmp/x" "$fs_home/x"
    chown -R "$user:$user" "$fs_tmp" "$fs_home"

    cd /tmp
}

function fs_relative_cleanup() {
    [ -n "$fs_sub" ] || return 0
    cd /
    rm -rf "/tmp/$fs_sub" "$HOMEDIR/$user/$fs_sub" "$HOMEDIR/$user/$fs_sub.txt"
}

function teardown() {
    fs_relative_cleanup
    stats_symlink_cleanup
}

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
        php_ver=$(v-list-sys-php plain 2>/dev/null | head -n1)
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

function validate_headers_domain() {
  local user=$1
  local domain=$2
  local webproof=$3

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

  # Test HTTP with  code redirect for some reasons due to 301 redirect it fails
  curl -i --resolve "${domain}:80:${domain_ip}" "http://${domain}"
  assert_success
  assert_output --partial "$webproof"

}

function validate_mail_domain() {
    local user=$1
    local domain=$2

    refute [ -z "$user" ]
    refute [ -z "$domain" ]

    run v-list-mail-domain $user $domain
    assert_success

    assert_dir_exist $HOMEDIR/$user/mail/$domain
    assert_dir_exist $HOMEDIR/$user/conf/mail/$domain
    assert_file_exist $HOMEDIR/$user/conf/mail/$domain/aliases
    if [ -n "$ANTISPAM_SYSTEM" ]; then
      assert_file_exist $HOMEDIR/$user/conf/mail/$domain/antispam
    fi
    if [ -n "$ANTIVIRUS_SYSTEM" ]; then
      assert_file_exist $HOMEDIR/$user/conf/mail/$domain/antivirus
    fi
    assert_file_exist $HOMEDIR/$user/conf/mail/$domain/fwd_only
    assert_file_exist $HOMEDIR/$user/conf/mail/$domain/ip
    assert_file_exist $HOMEDIR/$user/conf/mail/$domain/passwd
}

function validate_mail_account_path() {
    local user=$1
    local domain=$2
    local domain_idn=$3
    local account=$4

    local passwd="$HOMEDIR/$user/conf/mail/$domain/passwd"
    local accounts="$HOMEDIR/$user/conf/mail/$domain/accounts"
    local mailbox="$HOMEDIR/$user/mail/$domain_idn/$account"

    assert_dir_exist "$mailbox"

    local dovecot_version="$(dovecot --version | cut -f -2 -d .)"
    if [[ "$dovecot_version" = "2.4" ]]; then
        run grep "^$account:" "$passwd"
        assert_success
        assert_output --partial ":$mailbox:"
        run grep "^$account:" "$accounts"
        assert_success
        assert_output --partial ":$mailbox"
    else
        run grep "^$account:" "$passwd"
        assert_success
        assert_output --partial ":$HOMEDIR/$user:"
    fi

    # The UTF-8 domain must never end up in the mailbox path
    if [ "$domain" != "$domain_idn" ]; then
        run grep -F "$HOMEDIR/$user/mail/$domain/" "$passwd" "$accounts"
        assert_failure
    fi
}

# Print the files of a mail domain that hold its accounts, in any order of the lines
function mail_domain_account_files() {
    local file
    for file in passwd accounts aliases fwd_only limits; do
        echo "[$file]"
        LC_ALL=C sort "$HOMEDIR/$1/conf/mail/$2/$file"
    done
}

# Print the names of the links in the Exim configuration to a mail domain
function mail_domain_links() {
    find /etc/exim4/domains -maxdepth 1 -lname "$HOMEDIR/$1/conf/mail/$2" -printf '%f\n'
}

function validate_mail_domain_offline() {
    local domain=$1
    local system

    assert_link_not_exist "/etc/exim4/domains/$domain"
    for system in $WEB_SYSTEM $PROXY_SYSTEM; do
        assert_link_not_exist "/etc/$system/conf.d/domains/$WEBMAIL_ALIAS.$domain.conf"
        assert_link_not_exist "/etc/$system/conf.d/domains/$WEBMAIL_ALIAS.$domain.ssl.conf"
    done
}

# Print the zone file of a DNS domain without its serial number
function dns_zone_file() {
    sed -E '/^ +[0-9]{10}$/d' "$HOMEDIR/$1/conf/dns/$2.db"
}

function validate_webmail_domain() {
    local user=$1
    local domain=$2
    local webproof=$3
    local webpath=${4}

    refute [ -z "$user" ]
    refute [ -z "$domain" ]
    refute [ -z "$webproof" ]

    source $HESTIA/func/ip.sh

    USER_DATA=$HESTIA/data/users/$user
    local domain_ip=$(get_object_value 'web' 'DOMAIN' "$domain" '$IP')
    SSL=$(get_object_value 'mail' 'DOMAIN' "$domain" '$SSL')
    domain_ip=$(get_real_ip "$domain_ip")

    if [ ! -z "$webpath" ]; then
        assert_file_exist /var/lib/roundcube/$webpath
    fi

    if [ "$SSL" = "no" ]; then
        # Test HTTP
        run curl --location --silent --show-error --insecure  --resolve "webmail.${domain}:80:${domain_ip}" "http://webmail.${domain}/${webpath}"
        assert_success
        assert_output --partial "$webproof"

        # Test HTTP
        run curl  --location --silent --show-error --insecure --resolve "mail.${domain}:80:${domain_ip}" "http://mail.${domain}/${webpath}"
        assert_success
        assert_output --partial "$webproof"
    fi

    # Test HTTPS
    if [ "$SSL" = "yes" ]; then
        # Test HTTP with 301 redirect for some reasons due to 301 redirect it fails
        run curl --silent --show-error --insecure --resolve "webmail.${domain}:80:${domain_ip}" "http://webmail.${domain}/${webpath}"
        assert_success
        assert_output --partial "301 Moved Permanently"

        # Test HTTP with 301 redirect for some reasons due to 301 redirect it fails
        run curl --silent --show-error --insecure --resolve "mail.${domain}:80:${domain_ip}" "http://mail.${domain}/${webpath}"
        assert_success
        assert_output --partial "301 Moved Permanently"

        run v-list-mail-domain-ssl $user $domain
        assert_success

        run curl --location --silent --show-error --insecure --resolve "webmail.${domain}:443:${domain_ip}" "https://webmail.${domain}/${webpath}"
        assert_success
        assert_output --partial "$webproof"

        run curl --location --silent --show-error --insecure --resolve "mail.${domain}:443:${domain_ip}" "https://mail.${domain}/${webpath}"
        assert_success
        assert_output --partial "$webproof"
    fi
}

function validate_database(){
    local type=$1
    local database=$2
    local dbuser=$3
    local password=$4

    host_str=$(grep "HOST='localhost'" $HESTIA/conf/$type.conf)
    parse_object_kv_list "$host_str"
    if [ -z $PORT ]; then PORT=3306; fi

    refute [ -z "$HOST" ]
    refute [ -z "$PORT" ]
    refute [ -z "$database" ]
    refute [ -z "$dbuser" ]
    refute [ -z "$password" ]


    if [ "$type" = "mysql" ]; then
      # Create an connection to verify correct username / password has been set correctly
      tmpfile=$(mktemp /tmp/mysql.XXXXXX)
      echo "[client]">$tmpfile
      echo "host='$HOST'" >> $tmpfile
      echo "user='$dbuser'" >> $tmpfile
      echo "password='$password'" >> $tmpfile
      echo "port='$PORT'" >> $tmpfile
      chmod 600 $tmpfile

      sql_tmp=$(mktemp /tmp/query.XXXXXX)
      echo "show databases;" > $sql_tmp
      run mysql --defaults-file=$tmpfile < "$sql_tmp"

      assert_success
      assert_output --partial "$database"

      rm -f "$sql_tmp"
      rm -f "$tmpfile"
    else

      echo "*:*:*:$dbuser:$password" > /root/.pgpass
      chmod 600 /root/.pgpass
      run export PGPASSWORD="$password" | psql -h $HOST -U "$dbuser" -p $PORT -d "$database" --no-password  -c "\l"
      assert_success
      rm /root/.pgpass
    fi
}

function check_ip_banned(){
  local ip=$1
  local chain=$2

  run grep "IP='$ip' CHAIN='$chain'" $HESTIA/data/firewall/banlist.conf
  assert_success
  assert_output --partial "$ip"
}

function check_ip_not_banned(){
  local ip=$1
  local chain=$2
  run grep "IP='$ip' CHAIN='$chain'" $HESTIA/data/firewall/banlist.conf
  assert_failure E_ARGS
  refute_output
}


#----------------------------------------------------------#
#                           IP                             #
#----------------------------------------------------------#

@test "RDNS: Check reverse Dns validation" {
    # 1. PTR record for a IP should return a hostname(reverse) which in turn must resolve to the same IP addr(forward). (Full circle)
    #  `-> not implemented in `is_ip_rdns_valid` yet and also not tested here
    # 2. Reject rPTR records that match generic dynamic IP pool patterns

    local ip="54.200.1.22"
    local rdns="ec2-54-200-1-22.us-west-2.compute.amazonaws.com"
    run is_ip_rdns_valid "$ip"
    assert_failure
    refute_output

    local rdns="ec2.54.200.1.22.us-west-2.compute.amazonaws.com"
    run is_ip_rdns_valid "$ip"
    assert_failure
    refute_output

    local rdns="ec2-22-1-200-54.us-west-2.compute.amazonaws.com"
    run is_ip_rdns_valid "$ip"
    assert_failure
    refute_output

    local rdns="ec2.22.1.200.54.us-west-2.compute.amazonaws.com"
    run is_ip_rdns_valid "$ip"
    assert_failure
    refute_output

    local rdns="ec2-200-54-1-22.us-west-2.compute.amazonaws.com"
    run is_ip_rdns_valid "$ip"
    assert_failure
    refute_output

    local rdns="panel-22.mydomain.tld"
    run is_ip_rdns_valid "$ip"
    assert_success
    assert_output "$rdns"

    local rdns="mail.mydomain.tld"
    run is_ip_rdns_valid "$ip"
    assert_success
    assert_output "$rdns"

    local rdns="mydomain.tld"
    run is_ip_rdns_valid "$ip"
    assert_success
    assert_output "$rdns"

}

# Create the address files for the get_user_ip tests below $HESTIA, arguments are
# address, owner, status and NAT address
function add_test_ip() {
    mkdir -p "$HESTIA/data/ips"
    cat > "$HESTIA/data/ips/$1" << EOF
OWNER='$2'
STATUS='$3'
NAME=''
U_SYS_USERS=''
U_WEB_DOMAINS='0'
INTERFACE='eth0'
NETMASK='255.255.255.0'
NAT='$4'
EOF
}

@test "is_private_ipv4" {
    for ip in 10.0.0.2 172.16.0.1 172.31.255.254 192.168.1.1 100.64.0.1 100.127.255.254 169.254.10.1; do
        run is_private_ipv4 "$ip"
        assert_success
    done
    for ip in 1.10.0.2 172.15.0.1 172.32.0.1 192.169.1.1 100.63.0.1 100.128.0.1 109.1.1.1 203.0.113.10 2001:db8::1; do
        run is_private_ipv4 "$ip"
        assert_failure
    done
}

@test "get_user_ip prefers a public over a private address" {
    local HESTIA="$BATS_TEST_TMPDIR" ROOT_USER='admin' ip local_ip nat
    add_test_ip 10.0.0.2 admin shared
    add_test_ip 203.0.113.10 admin shared
    add_test_ip 203.0.113.9 admin shared

    # Shared addresses of a regular user, own addresses of the admin user
    for user in "$user" admin; do
        run get_user_ips
        assert_success
        assert_output $'203.0.113.10\n203.0.113.9\n10.0.0.2'

        get_user_ip
        assert_equal "$ip" '203.0.113.10'
        assert_equal "$local_ip" '203.0.113.10'
    done
}

@test "get_user_ip prefers a private address with NAT over one without" {
    local HESTIA="$BATS_TEST_TMPDIR" ROOT_USER='admin' ip local_ip nat
    add_test_ip 10.0.0.2 admin shared
    add_test_ip 192.168.1.5 admin shared 203.0.113.10

    get_user_ip
    assert_equal "$ip" '203.0.113.10'
    assert_equal "$local_ip" '192.168.1.5'
}

@test "get_user_ip uses a private address if there is no other" {
    local HESTIA="$BATS_TEST_TMPDIR" ROOT_USER='admin' ip local_ip nat
    add_test_ip 10.0.0.2 admin shared
    add_test_ip 192.168.1.5 admin shared

    get_user_ip
    assert_equal "$ip" '10.0.0.2'
}

@test "get_user_ip prefers a dedicated over a shared address" {
    local HESTIA="$BATS_TEST_TMPDIR" ROOT_USER='admin' ip local_ip nat
    add_test_ip 10.0.0.2 "$user" dedicated
    add_test_ip 203.0.113.10 admin shared

    get_user_ip
    assert_equal "$ip" '10.0.0.2'
}

@test "IPv6: sort_private_ips_last keeps IPv6 before private IPv4 addresses" {
    local HESTIA="$BATS_TEST_TMPDIR"
    add_test_ip 10.0.0.2 admin shared
    add_test_ip 203.0.113.10 admin shared
    add_test_ip 2001:db8::1 admin shared

    run sort_private_ips_last <<< $'10.0.0.2\n2001:db8::1\n203.0.113.10'
    assert_success
    assert_output $'2001:db8::1\n203.0.113.10\n10.0.0.2'
}

@test "IPv6: get_user_ip6s lists dedicated before shared addresses" {
    local HESTIA="$BATS_TEST_TMPDIR" ROOT_USER='admin' ipv6 local_ipv6
    add_test_ip 203.0.113.10 admin shared
    add_test_ip 2001:db8::1 admin shared
    add_test_ip 2001:db8::2 "$user" dedicated
    add_test_ip 2001:db8::3 "$user2" dedicated
    add_test_ip 2001:db8::4 admin dedicated

    run get_user_ip6s
    assert_success
    assert_output $'2001:db8::2\n2001:db8::1'

    get_user_ipv6
    assert_equal "$ipv6" '2001:db8::2'
    assert_equal "$local_ipv6" '2001:db8::2'
}

@test "IPv6: get_user_ips leaves out IPv6 addresses" {
    local HESTIA="$BATS_TEST_TMPDIR" ROOT_USER='admin'
    add_test_ip 203.0.113.10 admin shared
    add_test_ip 2001:db8::1 admin shared
    add_test_ip 2001:db8::2 "$user" dedicated

    run get_user_ips
    assert_success
    assert_output '203.0.113.10'
}

@test "IPv6: hst_detect_ip_version detects IPv6" {
    run hst_detect_ip_version "2001:db8::1"
    assert_success
    assert_output "6"
}

@test "IPv6: hst_detect_ip_version detects IPv6 CIDR" {
    run hst_detect_ip_version "2001:db8::/32"
    assert_success
    assert_output "6"
}

@test "IPv6: hst_detect_ip_version detects IPv4" {
    run hst_detect_ip_version "192.168.1.1"
    assert_success
    assert_output "4"
}

@test "IPv6: hst_detect_ip_version rejects invalid address" {
    run hst_detect_ip_version "not:an:ip:address"
    assert_failure
    refute_output
}

@test "IPv6: hst_detect_ip_version rejects prefix out of range" {
    run hst_detect_ip_version "2001:db8::1/129"
    assert_failure
    refute_output
}

@test "IPv6: is_ipv6_format_valid accepts valid address" {
    run is_ipv6_format_valid "2001:db8::1"
    assert_success
    refute_output
}

@test "IPv6: is_ipv6_format_valid rejects invalid address" {
    run is_ipv6_format_valid "2001:db8::zzzz"
    assert_failure $E_INVALID
    assert_output --partial 'invalid ipv6'
}

@test "IPv6: is_ipv6_format_valid rejects IPv4 address" {
    run is_ipv6_format_valid "192.168.1.1"
    assert_failure $E_INVALID
}

#----------------------------------------------------------#
#                         User                             #
#----------------------------------------------------------#

@test "User: Add new user" {
    run v-add-user $user $user $user@hestiacp.com default "Super Test"
    assert_success
    refute_output
}

@test "User: Add new user Failed 1" {
	run v-add-user 'jäap' $user $user@hestiacp2.com default "Super Test"
	assert_failure $E_INVALID
	assert_output --partial 'Error: invalid user format'
}
@test "User: Add new user Failed 2" {
	run v-add-user 'ëaap' $user $user@hestiacp2.com default "Super Test"
	assert_failure $E_INVALID
	assert_output --partial 'Error: invalid user format'
}

@test "User: Add new user Failed 3" {
	run v-add-user 'jaaẞ'  $user $user@hestiacp2.com default "Super Test"
	assert_failure $E_INVALID
	assert_output --partial 'Error: invalid user format'
}

@test "User: Add new user Failed 4" {
	run v-add-user '1234'  $user $user@hestiacp2.com default "Super Test"
	assert_failure $E_INVALID
	assert_output --partial 'Error: invalid user format'
}

@test "User: Add new user Failed 5" {
	run v-add-user '1aap'  $user $user@hestiacp2.com default "Super Test"
	assert_failure $E_INVALID
	assert_output --partial 'Error: invalid user format'
}

@test "User: Add new user Failed 6" {
	run v-add-user 'ib_Buffer'  $user $user@hestiacp2.com default "Super Test"
	assert_failure $E_INVALID
	assert_output --partial 'Error: The user name'
}

@test "User: Add new user Failed 7" {
	run v-add-user 'hello.com'  $user $user@hestiacp2.com default "Super Test"
	assert_failure $E_INVALID
	assert_output --partial 'Error: invalid user format'
}

@test "User: Add new user Failed 8" {
	run v-add-user 'ja|ap'  $user $user@hestiacp2.com default "Super Test"
	assert_failure $E_INVALID
	assert_output --partial 'Error: invalid user format'
}


@test "User: Add new user Success 1" {
	run v-add-user 'jaap01'  $user $user@hestiacp2.com default "Super Test"
	assert_success
	refute_output
}

@test "User: Add new user Success 1 Delete" {
	run v-delete-user jaap01
	assert_success
	refute_output
}

@test "User: Add new user Success 2" {
	run v-add-user 'buffer'  $user $user@hestiacp2.com default "Super Test"
	assert_success
	refute_output
}

@test "User: Add new user Success 2 Delete" {
	run v-delete-user buffer
	assert_success
	refute_output
}

@test "User: Change user password" {
    run v-change-user-password "$user" "$userpass2"
    assert_success
    refute_output
}

@test "User: Change user email" {
    run v-change-user-contact "$user" tester@hestiacp.com
    assert_success
    refute_output
}

@test "User: Change user contact invalid email " {
    run v-change-user-contact "$user" testerhestiacp.com
    assert_failure $E_INVALID
    assert_output --partial 'Error: invalid email format'
}

@test "User: Change user name" {
    run v-change-user-name "$user" "New name"
    assert_success
    refute_output
}

@test "User: Change user shell" {
    run v-change-user-shell $user bash
    assert_success
    refute_output

    run stat -c '%U' /home/$user
    assert_output --partial "$user"
		mount_file=$(systemd-escape -p --suffix=mount "/srv/jail/$user/home")
		assert_file_not_exist /etc/systemd/system/$mount_file
}

@test "User: Change user invalid shell" {
    run v-change-user-shell $user bashinvalid
    assert_failure $E_INVALID
    assert_output --partial 'shell bashinvalid is not valid'
}

@test "User: Change user nologin" {
    run v-change-user-shell $user nologin
    assert_success
    refute_output

    run stat -c '%U' /home/$user
    assert_output --partial 'root'
		mount_file=$(systemd-escape -p --suffix=mount "/srv/jail/$user/home/$user")
		assert_file_exist /etc/systemd/system/$mount_file
}

@test "User: Add WP-CLI with nologin shell" {
    # Homedir is root-owned with nologin, so the user cannot create
    # .wp-cli or .bash_aliases themselves
    run grep "^$user:" /etc/passwd
    assert_output --partial 'nologin'

    rm -rf "/home/$user/.wp-cli"

    run v-add-user-wp-cli $user
    assert_success
    refute_output

    assert_file_exist "/home/$user/.wp-cli/wp"
    run stat -c '%U' "/home/$user/.wp-cli" "/home/$user/.wp-cli/wp" "/home/$user/.bash_aliases"
    assert_success
    refute_output --partial 'root'

    run setpriv --reuid "$user" --regid "$user" --init-groups -- /home/$user/.wp-cli/wp --version
    assert_success
    assert_output --regexp '^WP-CLI [0-9]'

    run grep -c '^alias wp=' "/home/$user/.bash_aliases"
    assert_output '1'
}

@test "User: Add WP-CLI with nologin shell again" {
    run v-add-user-wp-cli $user
    assert_failure $E_EXISTS
    assert_output --partial 'WP-CLI already available'

    run grep -c '^alias wp=' "/home/$user/.bash_aliases"
    assert_output '1'

    rm -rf "/home/$user/.wp-cli"
    sed -i '/^alias wp=/d' "/home/$user/.bash_aliases"
}

@test "User: Change user bash with bubblewrap jail" {
    run v-change-user-shell $user jailbash
    assert_success
    refute_output

    run stat -c '%U' /home/$user
    assert_output --partial "$user"
		mount_file=$(systemd-escape -p --suffix=mount "/srv/jail/$user/home")
		assert_file_not_exist /etc/systemd/system/$mount_file
}

# v-*-fs-* commands must resolve relative paths against the caller's working
# directory, not against the directory user_exec runs from (#6058)
@test "FS: Relative path v-add-fs-file" {
    fs_relative_setup
    run v-add-fs-file $user "$fs_sub/new"
    assert_success
    refute_output
    assert_file_exist "$fs_tmp/new"
    assert_file_not_exist "$fs_home/new"
}

@test "FS: Relative path v-add-fs-directory" {
    fs_relative_setup
    run v-add-fs-directory $user "$fs_sub/new"
    assert_success
    refute_output
    assert_dir_exist "$fs_tmp/new"
    assert_dir_not_exist "$fs_home/new"
}

@test "FS: Relative path v-delete-fs-file" {
    fs_relative_setup
    run v-delete-fs-file $user "$fs_sub/x"
    assert_success
    refute_output
    assert_file_not_exist "$fs_tmp/x"
    assert_file_exist "$fs_home/x"
}

@test "FS: Relative path v-delete-fs-directory" {
    fs_relative_setup
    run v-delete-fs-directory $user "$fs_sub/dir"
    assert_success
    refute_output
    assert_dir_not_exist "$fs_tmp/dir"
    assert_dir_exist "$fs_home/dir"
}

@test "FS: Relative path v-copy-fs-file" {
    fs_relative_setup
    run v-copy-fs-file $user "$fs_sub/x" "$fs_sub/new"
    assert_success
    refute_output
    assert_file_exist "$fs_tmp/x"
    assert_file_not_exist "$fs_home/new"
    run cat "$fs_tmp/new"
    assert_output 'from tmp'
}

@test "FS: Relative path v-copy-fs-directory" {
    fs_relative_setup
    run v-copy-fs-directory $user "$fs_sub/dir" "$fs_sub/new"
    assert_success
    refute_output
    assert_dir_exist "$fs_tmp/dir"
    assert_dir_not_exist "$fs_home/new"
    run cat "$fs_tmp/new/f"
    assert_output 'from tmp'
}

@test "FS: Relative path v-move-fs-file" {
    fs_relative_setup
    run v-move-fs-file $user "$fs_sub/x" "$fs_sub/new"
    assert_success
    refute_output
    assert_file_not_exist "$fs_tmp/x"
    assert_file_exist "$fs_home/x"
    run cat "$fs_tmp/new"
    assert_output 'from tmp'
}

@test "FS: Relative path v-move-fs-directory" {
    fs_relative_setup
    run v-move-fs-directory $user "$fs_sub/dir" "$fs_sub/new"
    assert_success
    refute_output
    assert_dir_not_exist "$fs_tmp/dir"
    assert_dir_exist "$fs_home/dir"
    run cat "$fs_tmp/new/f"
    assert_output 'from tmp'
}

@test "FS: Relative path v-change-fs-file-permission" {
    fs_relative_setup
    run v-change-fs-file-permission $user "$fs_sub/x" 0600
    assert_success
    run stat -c '%a' "$fs_tmp/x"
    assert_output '600'
    run stat -c '%a' "$fs_home/x"
    assert_output '644'
}

@test "FS: Relative path v-check-fs-permission" {
    fs_relative_setup
    # Only readable when the path is resolved against /tmp
    rm "$fs_home/x"
    run v-check-fs-permission $user "$fs_sub/x"
    assert_success
    refute_output
}

@test "FS: Relative path v-open-fs-file" {
    fs_relative_setup
    run v-open-fs-file $user "$fs_sub/x"
    assert_success
    assert_output 'from tmp'
}

# These commands only accept paths in the home folder, so run them from a
# subfolder of it
@test "FS: Relative path v-get-fs-file-type" {
    command -v file > /dev/null || skip 'file is not installed'
    fs_relative_setup
    cd "$fs_home"
    run v-get-fs-file-type $user "dir/f"
    assert_success
    assert_output --partial 'text/plain'
}

@test "FS: Relative path v-list-fs-directory" {
    fs_relative_setup
    cd "$fs_home"
    run v-list-fs-directory $user "dir"
    assert_success
    assert_line --regexp '^f\|.*\|f$'
}

@test "FS: Relative path v-search-fs-object" {
    fs_relative_setup
    cd "$fs_home"
    run v-search-fs-object $user "f" "dir"
    assert_success
    assert_line --regexp '^f\|.*\|f$'
}

@test "FS: Relative path v-add-fs-archive" {
    fs_relative_setup
    run v-add-fs-archive $user "$fs_sub/new.tar.gz" "$fs_sub/x"
    assert_success
    refute_output
    assert_file_not_exist "$fs_home/new.tar.gz"
    run tar -xzOf "$fs_tmp/new.tar.gz"
    assert_success
    assert_output 'from tmp'
}

@test "FS: Relative path v-extract-fs-archive tar.gz" {
    fs_relative_setup
    tar -czf "$fs_tmp/new.tar.gz" -C "$fs_tmp" x
    run v-extract-fs-archive $user "$fs_sub/new.tar.gz" "$fs_sub/out"
    assert_success
    refute_output
    assert_dir_not_exist "$fs_home/out"
    run cat "$fs_tmp/out/x"
    assert_output 'from tmp'
}

@test "FS: v-extract-fs-archive 7z extracts into the destination folder" {
    if ! command -v p7zip > /dev/null || ! command -v 7zr > /dev/null; then
        skip 'p7zip is not installed'
    fi
    fs_relative_setup

    # p7zip extracts into its working directory, also with absolute paths
    echo 'from 7z' > "$fs_tmp/$fs_sub.txt"
    (cd "$fs_tmp" && 7zr a abs.7z "$fs_sub.txt" && cp abs.7z rel.7z) > /dev/null
    chown "$user:$user" "$fs_tmp/abs.7z" "$fs_tmp/rel.7z"

    run v-extract-fs-archive $user "$fs_tmp/abs.7z" "$fs_tmp/abs"
    assert_success
    refute_output
    assert_file_not_exist "$HOMEDIR/$user/$fs_sub.txt"
    run cat "$fs_tmp/abs/$fs_sub.txt"
    assert_output 'from 7z'

    run v-extract-fs-archive $user "$fs_sub/rel.7z" "$fs_sub/rel"
    assert_success
    refute_output
    assert_file_not_exist "$HOMEDIR/$user/$fs_sub.txt"
    run cat "$fs_tmp/rel/$fs_sub.txt"
    assert_output 'from 7z'
}

@test "User: Change user default ns" {
    run v-change-user-ns $user ns0.com ns1.com ns2.com ns3.com
    assert_success
    refute_output

    run v-list-user-ns "$user" plain
    assert_success
    assert_output --partial 'ns0.com'
}

@test "User: Change user language" {
  run v-change-user-language $user "nl"
  assert_success
  refute_output
}

@test "User: Change user language (Does not exist)" {
  run v-change-user-language $user "aa"
  assert_failure $E_NOTEXIST
}

@test "User: Change user sort order" {
  run v-change-user-sort-order $user "name"
  assert_success
  refute_output

  run tail -n 1 "$HESTIA/data/users/$user/history.log"
  assert_output --partial "Default sort order changed (Value: name)."
}

@test "User: Change user theme" {
  run v-change-user-theme $user "flat"
  assert_success
  refute_output
}

@test "User: Change user theme (Does not exist)" {
  run v-change-user-theme $user "aa"
  assert_failure $E_NOTEXIST
}

@test "User: Change user login ip" {
  run v-change-user-config-value $user "LOGIN_USE_IPLIST" "1.2.3.4,1.2.3.5"
  assert_success
  refute_output
}

@test "User: Change user login ip (Failed)" {
  run v-change-user-config-value $user "LOGIN_USE_IPLIST" "'; echo 'jaap'; echo '"
  assert_failure $E_INVALID
}

@test "User: Add user notification" {
  run v-add-user-notification $user "Test message" "Message"
  assert_success
  refute_output
}

@test "User: Add user notification with XSS payload is sanitized" {
  run v-add-user-notification $user "XSS test" "<p>safe</p><script>alert(document.cookie)</script><img src=x onerror=alert(1)>"
  assert_success
  refute_output

  run v-list-user-notifications $user csv
  assert_success
  assert_output --partial '<p>safe</p>'
  refute_output --partial '<script>'
  refute_output --partial 'onerror'

  run v-delete-user-notification $user 2
  assert_success
  refute_output
}

@test "User: Acknowledge user notification" {
  run v-acknowledge-user-notification $user 1
  assert_success
  refute_output
}
@test "User: List user notification" {
  run v-list-user-notifications $user csv
  assert_success
  assert_output --partial "1,\"Test message\",\"Message\",yes"
}
@test "User: Delete user notification" {
  run v-delete-user-notification $user 1
  assert_success
  refute_output
}

@test "User: Get User salt ipv4" {
  run v-get-user-salt $user 192.168.2.10
  assert_success
}

@test "User: Get User salt ipv4 invalid" {
  run v-get-user-salt $user 192.168.992.10
  assert_failure $E_INVALID
}

@test "User: Get User salt ipv6" {
  run v-get-user-salt $user "21DA:D3:0:2F3B:2AA:FF:FE28:9C5A"
  assert_success
}

@test "User: Get User salt ipv6 not exists" {
  run v-get-user-salt "notexists" "21DA:D3:0:2F3B:2AA:FF:FE28:9C5B"
  assert_failure $E_PASSWORD
}

@test "User: Get User salt ipv6 invalid" {
  run v-get-user-salt "$user" "21DA:D3:0:2F3B:ZZZ:FF:FE28:9C5B"
  assert_failure $E_INVALID
}

@test "User: Check user password" {
  run v-check-user-password $user "$userpass2" 192.168.2.10 'no'
  assert_success
}

@test "User: Check user password Incorrect password" {
  run v-check-user-password $user "$userpass1" 192.168.2.10 'no'
  assert_failure $E_PASSWORD
}

@test "User: Check user hash ipv4" {
  hash=$(v-check-user-password $user "$userpass2" 192.168.2.10 'yes');
  run v-check-user-hash $user $hash 192.168.2.10
  assert_success
}

@test "User: Check user hash ipv6" {
  hash=$(v-check-user-password $user "$userpass2" 21DA:D3:0:2F3B:2AA:FF:FE28:9C5A 'yes');
  run v-check-user-hash $user $hash 21DA:D3:0:2F3B:2AA:FF:FE28:9C5A
  assert_success
}

@test "User: Check user hash ipv6 incorrect" {
  run v-check-user-hash $user 'jafawefaweijawe' 21DA:D3:0:2F3B:2AA:FF:FE28:9C5A
  assert_failure $E_PASSWORD
}

@test "User: Check user password and salt with sha-512 rounds parameter" {
  orig_shadow=$(awk -v user="$user" -F : 'user == $1 {print $2}' /etc/shadow)
  rounds_hash=$(perl -e 'print crypt($ARGV[0], $ARGV[1])' "$userpass2" '$6$rounds=24000$g7cdSalt12345678$')
  [[ "$rounds_hash" == '$6$rounds=24000$g7cdSalt12345678$'* ]]
  chmod u+w /etc/shadow
  sed -i "s|^$user:[^:]*:|$user:$rounds_hash:|" /etc/shadow
  chmod u-w /etc/shadow

  run v-get-user-salt $user 192.168.2.10 json
  assert_success
  assert_output --partial '"METHOD": "sha-512"'
  assert_output --partial '"SALT": "rounds=24000$g7cdSalt12345678"'

  run v-check-user-password $user "$userpass2" 192.168.2.10 'no'
  assert_success

  run v-check-user-password $user "$userpass1" 192.168.2.10 'no'
  assert_failure $E_PASSWORD

  hash=$(v-check-user-password $user "$userpass2" 192.168.2.10 'yes')
  run v-check-user-hash $user "$hash" 192.168.2.10
  assert_success

  chmod u+w /etc/shadow
  sed -i "s|^$user:[^:]*:|$user:$orig_shadow:|" /etc/shadow
  chmod u-w /etc/shadow
}

@test "User: DES and MD5 password hashes are rejected" {
  local salt weak_hash salt_status password_status hash_status
  orig_shadow=$(awk -v user="$user" -F : 'user == $1 {print $2}' /etc/shadow)

  for salt in 'ab' '$1$abcdefgh$'; do
    weak_hash=$(perl -e 'print crypt($ARGV[0], $ARGV[1])' "$userpass2" "$salt")
    [[ "$weak_hash" == "$salt"* ]]

    salt_status=0 password_status=0 hash_status=0
    chmod u+w /etc/shadow
    sed -i "s|^$user:[^:]*:|$user:$weak_hash:|" /etc/shadow
    v-get-user-salt $user 192.168.2.10 json || salt_status=$?
    v-check-user-password $user "$userpass2" 192.168.2.10 'no' || password_status=$?
    v-check-user-hash $user "$weak_hash" 192.168.2.10 || hash_status=$?
    # Restore the password before the checks, the next tests need it
    sed -i "s|^$user:[^:]*:|$user:$orig_shadow:|" /etc/shadow
    chmod u-w /etc/shadow

    assert_equal "$salt_status" "$E_PASSWORD"
    assert_equal "$password_status" "$E_PASSWORD"
    assert_equal "$hash_status" "$E_PASSWORD"
  done

  run v-generate-password-hash des ab "$userpass2"
  assert_failure
  run v-generate-password-hash md5 abcdefgh "$userpass2"
  assert_failure
}

@test "User: Log user login ipv4" {
  session="bats$(random 12)"
  run v-log-user-login $user 192.168.2.10 success "$session" "bats-agent"
  assert_success
  refute_output
  assert_file_contains "$HESTIA/data/users/$user/auth.log" "IP='192.168.2.10' ACTION='login' STATUS='success' USER_AGENT='bats-agent' SESSION='$session' ACTIVE='yes'"
}

@test "User: Log user login ipv6" {
  session="bats$(random 12)"
  run v-log-user-login $user "21DA:D3:0:2F3B:2AA:FF:FE28:9C5A" success "$session" "bats-agent"
  assert_success
  refute_output
  assert_file_contains "$HESTIA/data/users/$user/auth.log" "IP='21DA:D3:0:2F3B:2AA:FF:FE28:9C5A' ACTION='login' STATUS='success' USER_AGENT='bats-agent' SESSION='$session' ACTIVE='yes'"
}

@test "User: Log user login ipv6 failed with system auth.log" {
  session="bats$(random 12)"
  run v-log-user-login $user "2001:db8::1" failed "$session" "bats-agent" yes "bats-$session"
  assert_success
  refute_output
  assert_file_contains "$HESTIA/data/users/$user/auth.log" "IP='2001:db8::1' ACTION='login' STATUS='failed' USER_AGENT='bats-agent' SESSION='$session' ACTIVE='no'"
  assert_file_contains "$HESTIA/log/auth.log" "$user 2001:db8::1 failed to login (bats-$session)"
}

@test "User: Log user login invalid ip" {
  run v-log-user-login $user 192.168.992.10 success "bats$(random 12)" "bats-agent"
  assert_failure $E_INVALID
  run v-log-user-login $user "21DA:D3:0:2F3B:ZZZ:FF:FE28:9C5A" success "bats$(random 12)" "bats-agent"
  assert_failure $E_INVALID
}

@test "User: Log user login invalid status" {
  run v-log-user-login $user 192.168.2.10 "success' INJECTED='1" "bats$(random 12)" "bats-agent"
  assert_failure $E_INVALID
  run v-log-user-login $user 192.168.2.10 $'success\nDATE=1' "bats$(random 12)" "bats-agent"
  assert_failure $E_INVALID
  refute grep -q "INJECTED" "$HESTIA/data/users/$user/auth.log"
}

@test "User: Log user login creates auth.log with mode 660" {
  authlog="$HESTIA/data/users/$user/auth.log"
  if [ -e "$authlog" ]; then mv "$authlog" "$authlog.bats"; fi
  run v-log-user-login $user 192.168.2.10 success "bats$(random 12)" "bats-agent"
  mode=$(stat -c '%a' "$authlog")
  rm -f "$authlog"
  if [ -e "$authlog.bats" ]; then mv "$authlog.bats" "$authlog"; fi
  assert_success
  [ "$mode" = "660" ]
}

@test "User: Log user login refuses symlinked user auth.log" {
  authlog="$HESTIA/data/users/$user/auth.log"
  target="$BATS_TEST_TMPDIR/auth.log.target"
  touch "$target"
  if [ -e "$authlog" ]; then mv "$authlog" "$authlog.bats"; fi
  ln -s "$target" "$authlog"
  run v-log-user-login $user 192.168.2.10 success "bats$(random 12)" "bats-agent"
  rm -f "$authlog"
  if [ -e "$authlog.bats" ]; then mv "$authlog.bats" "$authlog"; fi
  assert_failure $E_FORBIDEN
  assert_file_empty "$target"
}

@test "User: Log user login refuses symlinked system auth.log" {
  authlog="$HESTIA/log/auth.log"
  target="$BATS_TEST_TMPDIR/auth.log.target"
  touch "$target"
  if [ -e "$authlog" ]; then mv "$authlog" "$authlog.bats"; fi
  ln -s "$target" "$authlog"
  run v-log-user-login $user 192.168.2.10 failed "bats$(random 12)" "bats-agent" yes "bats"
  rm -f "$authlog"
  if [ -e "$authlog.bats" ]; then mv "$authlog.bats" "$authlog"; fi
  assert_failure $E_FORBIDEN
  assert_file_empty "$target"
}

@test "Access key: Invalid key with newline is not injected in auth.log" {
  marker="INJECTED$(random 12)"
  ip="192.168.3.$((RANDOM % 254 + 1))"
  run v-check-access-key $'abc\n2026-01-01 00:00:00 '"$marker"' 127.0.0.1 v-list-users successfully launched' secret v-list-users "$ip"
  assert_failure $E_PASSWORD
  assert_output --partial "Error:"
  refute grep -q "$marker" "$HESTIA/log/auth.log"
  assert_file_contains "$HESTIA/log/auth.log" " api $ip failed to login"
}

@test "Access key: Comment with a line break is refused" {
  run v-add-access-key $user '' $'first\nUSER admin\nPERMISSIONS admin\nlast'
  assert_failure $E_INVALID
}

@test "Access key: Comment in a key file can't change the owner of the key" {
  # A key file as it was written before the comment check refused line breaks
  key="BATS$(random 16)"
  install -d -m 750 "$HESTIA/data/access-keys"
  printf "SECRET_ACCESS_KEY='%s'\nUSER='%s'\nPERMISSIONS=''\nCOMMENT='first\nUSER admin\nPERMISSIONS admin\nlast'\nTIME='00:00:00'\nDATE='2026-01-01'\n" \
    "$(random 40)" "$user" > "$HESTIA/data/access-keys/$key"
  run v-list-access-key "$key" json
  rm -f "$HESTIA/data/access-keys/$key"
  assert_success
  assert_output --partial "\"USER\": \"$user\""
  assert_output --partial '"PERMISSIONS": []'
}

#----------------------------------------------------------#
#                        Passkeys                          #
#----------------------------------------------------------#

# Creates a random base64url challenge
function passkey_challenge() {
    head -c 32 /dev/urandom | base64 | tr '+/' '-_' | tr -d '=\n'
}

# Prints the values of a passkey login response: CLIENT_DATA AUTHENTICATOR_DATA SIGNATURE
function passkey_login_response() {
    $HESTIA_PHP "$BATS_TEST_DIRNAME/passkey-fixture.php" login /tmp/hestia-test-passkey.pem \
        "${3:-panel.test-5285.hestiacp.com}" "${4:-https://panel.test-5285.hestiacp.com:8083}" "$1" "$2" "${5:-5}"
}

@test "Passkey: List passkeys of a user without passkeys" {
  run v-list-user-passkeys $user json
  assert_success
  assert_output "{
}"
}

@test "Passkey: Add passkey" {
  challenge=$(passkey_challenge)
  read -r client_data attestation credential_id < <($HESTIA_PHP "$BATS_TEST_DIRNAME/passkey-fixture.php" register /tmp/hestia-test-passkey.pem panel.test-5285.hestiacp.com https://panel.test-5285.hestiacp.com:8083 "$challenge")
  echo "passkey_credential_id=$credential_id" >> /tmp/hestia-test-env.sh

  run v-add-user-passkey $user panel.test-5285.hestiacp.com https://panel.test-5285.hestiacp.com:8083 dGVzdC1oYW5kbGU "$challenge" "$client_data" "$attestation" "Test passkey"
  assert_success
  refute_output

  run v-list-user-passkeys $user csv
  assert_success
  assert_output --partial '1,"Test passkey",panel.test-5285.hestiacp.com,'
}

@test "Passkey: Add passkey with a wrong origin" {
  challenge=$(passkey_challenge)
  read -r client_data attestation credential_id < <($HESTIA_PHP "$BATS_TEST_DIRNAME/passkey-fixture.php" register /tmp/hestia-test-passkey-2.pem panel.test-5285.hestiacp.com https://evil.test-5285.hestiacp.com:8083 "$challenge")

  run v-add-user-passkey $user panel.test-5285.hestiacp.com https://panel.test-5285.hestiacp.com:8083 dGVzdC1oYW5kbGU "$challenge" "$client_data" "$attestation" "Wrong origin"
  assert_failure $E_INVALID
  assert_output --partial "invalid origin"
  rm -f /tmp/hestia-test-passkey-2.pem
}

@test "Passkey: Add passkey with a wrong challenge" {
  challenge=$(passkey_challenge)
  read -r client_data attestation credential_id < <($HESTIA_PHP "$BATS_TEST_DIRNAME/passkey-fixture.php" register /tmp/hestia-test-passkey-2.pem panel.test-5285.hestiacp.com https://panel.test-5285.hestiacp.com:8083 "$challenge")

  run v-add-user-passkey $user panel.test-5285.hestiacp.com https://panel.test-5285.hestiacp.com:8083 dGVzdC1oYW5kbGU "$(passkey_challenge)" "$client_data" "$attestation" "Wrong challenge"
  assert_failure $E_INVALID
  rm -f /tmp/hestia-test-passkey-2.pem
}

@test "Passkey: Add passkey with an IP address as relying party" {
  run v-add-user-passkey $user 198.18.0.1 https://198.18.0.1:8083 dGVzdC1oYW5kbGU "$(passkey_challenge)" e30 o2Nm "IP address"
  assert_failure $E_INVALID
}

@test "Passkey: Check passkey login" {
  challenge=$(passkey_challenge)
  read -r client_data authenticator_data signature < <(passkey_login_response "$challenge" 1)

  run v-check-user-passkey "$passkey_credential_id" panel.test-5285.hestiacp.com https://panel.test-5285.hestiacp.com:8083 "$challenge" "$client_data" "$authenticator_data" "$signature" dGVzdC1oYW5kbGU 198.18.0.1
  assert_success
  assert_output "$user"
  assert_file_contains "$HESTIA/log/auth.log" "$user 198.18.0.1 successfully logged in (passkey)"
}

@test "Passkey: Check passkey login with a sign count that did not increase" {
  challenge=$(passkey_challenge)
  read -r client_data authenticator_data signature < <(passkey_login_response "$challenge" 1)

  run v-check-user-passkey "$passkey_credential_id" panel.test-5285.hestiacp.com https://panel.test-5285.hestiacp.com:8083 "$challenge" "$client_data" "$authenticator_data" "$signature" dGVzdC1oYW5kbGU 198.18.0.1
  assert_failure $E_PASSWORD
}

@test "Passkey: Check passkey login without user verification" {
  challenge=$(passkey_challenge)
  read -r client_data authenticator_data signature < <(passkey_login_response "$challenge" 3 "" "" 1)

  run v-check-user-passkey "$passkey_credential_id" panel.test-5285.hestiacp.com https://panel.test-5285.hestiacp.com:8083 "$challenge" "$client_data" "$authenticator_data" "$signature" dGVzdC1oYW5kbGU 198.18.0.1
  assert_failure $E_PASSWORD
}

@test "Passkey: Check passkey login with a wrong relying party" {
  challenge=$(passkey_challenge)
  read -r client_data authenticator_data signature < <(passkey_login_response "$challenge" 4 other.test-5285.hestiacp.com https://other.test-5285.hestiacp.com:8083)

  run v-check-user-passkey "$passkey_credential_id" other.test-5285.hestiacp.com https://other.test-5285.hestiacp.com:8083 "$challenge" "$client_data" "$authenticator_data" "$signature" dGVzdC1oYW5kbGU 198.18.0.1
  assert_failure $E_PASSWORD
}

@test "Passkey: Check passkey login with a wrong user handle" {
  challenge=$(passkey_challenge)
  read -r client_data authenticator_data signature < <(passkey_login_response "$challenge" 5)

  run v-check-user-passkey "$passkey_credential_id" panel.test-5285.hestiacp.com https://panel.test-5285.hestiacp.com:8083 "$challenge" "$client_data" "$authenticator_data" "$signature" b3RoZXItaGFuZGxl 198.18.0.1
  assert_failure $E_PASSWORD
}

@test "Passkey: Check passkey login with an unknown passkey" {
  challenge=$(passkey_challenge)
  read -r client_data authenticator_data signature < <(passkey_login_response "$challenge" 6)

  run v-check-user-passkey dW5rbm93bi1wYXNza2V5 panel.test-5285.hestiacp.com https://panel.test-5285.hestiacp.com:8083 "$challenge" "$client_data" "$authenticator_data" "$signature" dGVzdC1oYW5kbGU 198.18.0.1
  assert_failure $E_PASSWORD
  assert_file_contains "$HESTIA/log/auth.log" "unknown 198.18.0.1 failed to login (passkey)"
}

@test "Passkey: Delete passkey" {
  run v-delete-user-passkey $user 1
  assert_success
  refute_output

  run v-list-user-passkeys $user plain
  assert_success
  refute_output

  challenge=$(passkey_challenge)
  read -r client_data authenticator_data signature < <(passkey_login_response "$challenge" 7)
  run v-check-user-passkey "$passkey_credential_id" panel.test-5285.hestiacp.com https://panel.test-5285.hestiacp.com:8083 "$challenge" "$client_data" "$authenticator_data" "$signature" dGVzdC1oYW5kbGU 198.18.0.1
  assert_failure $E_PASSWORD
  rm -f /tmp/hestia-test-passkey.pem
}

@test "Passkey: Delete passkey that doesn't exist" {
  run v-delete-user-passkey $user 1
  assert_failure $E_NOTEXIST
}

#----------------------------------------------------------#
#                         Cron                             #
#----------------------------------------------------------#

@test "Cron: Add cron job" {
    run v-add-cron-job $user 1 1 1 1 1 echo
    assert_success
    refute_output
}

@test "Cron: Suspend cron job" {
    run v-suspend-cron-job $user 1
    assert_success
    refute_output
}

@test "Cron: Unsuspend cron job" {
    run v-unsuspend-cron-job $user 1
    assert_success
    refute_output
}

@test "Cron: Delete cron job" {
    run v-delete-cron-job $user 1
    assert_success
    refute_output
}

@test "Cron: Add cron job (duplicate)" {
    run v-add-cron-job $user 1 1 1 1 1 echo 1
    assert_success
    refute_output

    run v-add-cron-job $user 1 1 1 1 1 echo 1
    assert_failure $E_EXISTS
    assert_output --partial 'JOB=1 already exists'
}

@test "Cron: Second cron job" {
    run v-add-cron-job $user 2 2 2 2 2 echo 2
    assert_success
    refute_output
}

@test "Cron: Two cron jobs must be listed" {
    run v-list-cron-jobs $user csv
    assert_success
    assert_line --partial '1,1,1,1,1,"echo",no'
    assert_line --partial '2,2,2,2,2,"echo",no'
}

@test "Cron: rebuild" {
    run v-rebuild-cron-jobs $user
    assert_success
    refute_output
}

#----------------------------------------------------------#
#                          IP                              #
#----------------------------------------------------------#

@test "Ip: Add new ip on first interface" {
    interface=$(v-list-sys-interfaces plain | head -n 1)
    run ip link show dev $interface
    assert_success

    local a2_rpaf="/etc/$WEB_SYSTEM/mods-enabled/rpaf.conf"
    local a2_remoteip="/etc/$WEB_SYSTEM/mods-enabled/remoteip.conf"

    # Save initial state
    echo "interface=${interface}" >> /tmp/hestia-test-env.sh
    [ -f "$a2_rpaf" ]     && file_hash1=$(cat $a2_rpaf     |md5sum |cut -d" " -f1) && echo "a2_rpaf_hash='${file_hash1}'"     >> /tmp/hestia-test-env.sh
    [ -f "$a2_remoteip" ] && file_hash2=$(cat $a2_remoteip |md5sum |cut -d" " -f1) && echo "a2_remoteip_hash='${file_hash2}'" >> /tmp/hestia-test-env.sh


    local ip="198.18.0.12"
    run v-add-sys-ip $ip 255.255.255.255 $interface $user
    assert_success
    refute_output

    assert_file_exist /etc/$WEB_SYSTEM/conf.d/$ip.conf
    assert_file_exist $HESTIA/data/ips/$ip
    assert_file_contains $HESTIA/data/ips/$ip "OWNER='$user'"
    assert_file_contains $HESTIA/data/ips/$ip "INTERFACE='$interface'"

    if [ -n "$PROXY_SYSTEM" ]; then
        assert_file_exist /etc/$PROXY_SYSTEM/conf.d/$ip.conf
        [ -f "$a2_rpaf" ] && assert_file_contains "$a2_rpaf" "RPAFproxy_ips.*$ip\b"
        [ -f "$a2_remoteip" ] && assert_file_contains "$a2_remoteip" "RemoteIPInternalProxy $ip\$"
    fi

}

@test "Ip: [Ubuntu] Netplan file updated" {
   # Skip if Debian
   if [ $(lsb_release -s -i) != "Ubuntu" ]; then
   skip
   fi

   # Test will fail if systemd (For example Proxmox) is used for setting ip addresses. How ever there is no "decent" way to check if Netplan is used except via the method used in v-add-sys-ip and there for breaking the reason to test this. How ever if the test used in v-add-sys-ip fails it still should check if it exists!

   assert_file_exist /etc/netplan/60-hestia.yaml

   # also check if file contains the newly added ip
   assert_file_contains /etc/netplan/60-hestia.yaml "$ip"
}

@test "Ip: [Debian] Netplan file updated" {
   # Skip with netplan
   if [ $(lsb_release -s -i) = "Ubuntu" ]; then
	 skip
	 fi

   assert_file_exist  /etc/network/interfaces
   assert_file_contains  /etc/network/interfaces "$ip"
}

@test "Ip: Add ip (duplicate)" {
    run v-add-sys-ip 198.18.0.12 255.255.255.255 $interface $user
    assert_failure $E_EXISTS
}

@test "Ip: Add extra ip" {
    local ip="198.18.0.121"
    run v-add-sys-ip $ip 255.255.255.255 $interface $user
    assert_success
    refute_output

    assert_file_exist /etc/$WEB_SYSTEM/conf.d/$ip.conf
    assert_file_exist $HESTIA/data/ips/$ip
    assert_file_contains $HESTIA/data/ips/$ip "OWNER='$user'"
    assert_file_contains $HESTIA/data/ips/$ip "INTERFACE='$interface'"

    if [ -n "$PROXY_SYSTEM" ]; then
        assert_file_exist /etc/$PROXY_SYSTEM/conf.d/$ip.conf
        local a2_rpaf="/etc/$WEB_SYSTEM/mods-enabled/rpaf.conf"
        [ -f "$a2_rpaf" ] && assert_file_contains "$a2_rpaf" "RPAFproxy_ips.*$ip\b"

        local a2_remoteip="/etc/$WEB_SYSTEM/mods-enabled/remoteip.conf"
        [ -f "$a2_remoteip" ] && assert_file_contains "$a2_remoteip" "RemoteIPInternalProxy $ip\$"
    fi
}

@test "Ip: HTTP/3 reuseport listener is set once per IP" {
    if ! nginx -V 2>&1 | grep -q http_v3_module; then
        skip "nginx without http_v3_module"
    fi
    local conf="/etc/nginx/conf.d/198.18.0.121.conf"
    assert_file_contains "$conf" "listen\s\+198.18.0.121:443 quic reuseport;"

    # Not added a second time
    source $HESTIA/func/domain.sh
    process_quic_reuseport_ip "$conf"
    run grep -c "quic reuseport;" "$conf"
    assert_output "1"
    run nginx -t
    assert_success
}

@test "Ip: Delete ip 198.18.0.12" {
    local ip="198.18.0.12"
    run v-delete-sys-ip $ip
    assert_success
    refute_output

    assert_file_not_exist /etc/$WEB_SYSTEM/conf.d/$ip.conf
    assert_file_not_exist $HESTIA/data/ips/$ip
}

@test "Ip: [Ubuntu] Netplan file changed" {
	 # Skip if Debian
	 if [ $(lsb_release -s -i) != "Ubuntu" ]; then
	 skip
	 fi

	 ip="198.18.0.121"
	 assert_file_exist /etc/netplan/60-hestia.yaml
	 assert_file_contains /etc/netplan/60-hestia.yaml "$ip"
}

@test "Ip: Delete ip 198.18.0.121" {
	ip="198.18.0.121"
	run v-delete-sys-ip $ip
	assert_success
	refute_output

	assert_file_not_exist /etc/$WEB_SYSTEM/conf.d/$ip.conf
	assert_file_not_exist $HESTIA/data/ips/$ip

	if [ -n "$PROXY_SYSTEM" ]; then
			assert_file_not_exist /etc/$PROXY_SYSTEM/conf.d/$ip.conf
	fi

	# remoteip and rpaf config hashes must match the initial one
	if [ ! -z "$a2_rpaf_hash" ]; then
			local a2_rpaf="/etc/$WEB_SYSTEM/mods-enabled/rpaf.conf"
			file_hash=$(cat $a2_rpaf |md5sum |cut -d" " -f1)
			assert_equal "$file_hash" "$a2_rpaf_hash"
	fi
	if [ ! -z "$a2_remoteip_hash" ]; then
			local a2_remoteip="/etc/$WEB_SYSTEM/mods-enabled/remoteip.conf"
			file_hash=$(cat $a2_remoteip |md5sum |cut -d" " -f1)
			assert_equal "$file_hash" "$a2_remoteip_hash"
	fi
}

@test "Ip: v-list-user-ips lists dedicated before shared addresses" {
    add_test_ip 10.255.0.2 "$user" dedicated
    add_test_ip 10.255.0.1 "$ROOT_USER" shared
    add_test_ip 203.0.113.10 "$ROOT_USER" shared
    run v-list-user-ips $user plain
    rm -f "$HESTIA"/data/ips/{10.255.0.2,10.255.0.1,203.0.113.10}
    assert_success

    # Leave out the addresses of the test server
    run awk '$1 ~ /^(10\.255\.0|203\.0\.113)\./ {print $1}' <<< "$output"
    assert_output $'10.255.0.2\n203.0.113.10\n10.255.0.1'
}

@test "Ip: Add IP for rest of the test" {
    local ip="198.18.0.125"
    run v-add-sys-ip $ip 255.255.255.255 $interface $user
    assert_success
    refute_output

    assert_file_exist /etc/$WEB_SYSTEM/conf.d/$ip.conf
    assert_file_exist $HESTIA/data/ips/$ip
    assert_file_contains $HESTIA/data/ips/$ip "OWNER='$user'"
    assert_file_contains $HESTIA/data/ips/$ip "INTERFACE='$interface'"

    if [ -n "$PROXY_SYSTEM" ]; then
        assert_file_exist /etc/$PROXY_SYSTEM/conf.d/$ip.conf
        local a2_rpaf="/etc/$WEB_SYSTEM/mods-enabled/rpaf.conf"
        [ -f "$a2_rpaf" ] && assert_file_contains "$a2_rpaf" "RPAFproxy_ips.*$ip\b"

        local a2_remoteip="/etc/$WEB_SYSTEM/mods-enabled/remoteip.conf"
        [ -f "$a2_remoteip" ] && assert_file_contains "$a2_remoteip" "RemoteIPInternalProxy $ip\$"
    fi
}

@test "Ip: Add new ipv6" {
    local ip="2001:db8:1::10"
    run v-add-sys-ip $ip /64 $interface $user
    assert_success
    refute_output

    assert_file_exist $HESTIA/data/ips/$ip
    assert_file_contains $HESTIA/data/ips/$ip "OWNER='$user'"
    assert_file_contains $HESTIA/data/ips/$ip "INTERFACE='$interface'"
    assert_file_contains $HESTIA/data/ips/$ip "VERSION='6'"

    if [ -n "$WEB_SYSTEM" ]; then
        assert_file_exist /etc/$WEB_SYSTEM/conf.d/$ip.conf
    fi
    if [ -n "$PROXY_SYSTEM" ]; then
        assert_file_exist /etc/$PROXY_SYSTEM/conf.d/$ip.conf
    fi
}

@test "Ip: Add ipv6 (duplicate)" {
    run v-add-sys-ip "2001:db8:1::10" /64 $interface $user
    assert_failure $E_EXISTS
}

@test "Ip: Add ipv6 (invalid format)" {
    run v-add-sys-ip "2001:db8:zzzz::1" /64 $interface $user
    assert_failure $E_INVALID
}

@test "Ip: Change ipv6 name" {
    run v-change-sys-ip-name "2001:db8:1::10" ipv6.example.com
    assert_success
    refute_output

    assert_file_contains $HESTIA/data/ips/2001:db8:1::10 "NAME='ipv6.example.com'"
}

@test "Ip: Delete the test ipv6" {
    local ip="2001:db8:1::10"
    run v-delete-sys-ip $ip
    assert_success
    refute_output

    assert_file_not_exist $HESTIA/data/ips/$ip
    if [ -n "$WEB_SYSTEM" ]; then
        assert_file_not_exist /etc/$WEB_SYSTEM/conf.d/$ip.conf
    fi
}

#----------------------------------------------------------#
#                         WEB                              #
#----------------------------------------------------------#

@test "WEB: Add web domain" {
    run v-add-web-domain $user $domain 198.18.0.125
    assert_success
    refute_output

    echo -e "<?php\necho 'Hestia Test:'.(4*3);" > $HOMEDIR/$user/web/$domain/public_html/php-test.php
    validate_web_domain $user $domain 'Hestia Test:12' 'php-test.php'
    rm $HOMEDIR/$user/web/$domain/public_html/php-test.php
}

@test "WEB: Apache does not serve dotenv files" {
    if [ "$WEB_SYSTEM" != "apache2" ]; then
        skip "Apache is not installed"
    fi

    USER_DATA=$HESTIA/data/users/$user
    local domain_ip=$(get_real_ip "$(get_object_value 'web' 'DOMAIN' "$domain" '$IP')")
    local domain_idn=$(idn2 $domain)
    local pub="$HOMEDIR/$user/web/$domain/public_html"

    printf 'APP_SECRET=test\n' > "$pub/.env"
    printf 'APP_SECRET=test\n' > "$pub/.env.production"
    printf 'ok\n' > "$pub/dotenv-probe.txt"

    run curl --silent --output /dev/null --write-out '%{http_code}' \
        --resolve "${domain_idn}:${WEB_PORT}:${domain_ip}" \
        "http://${domain_idn}:${WEB_PORT}/dotenv-probe.txt"
    assert_success
    assert_output "200"

    run curl --silent --output /dev/null --write-out '%{http_code}' \
        --resolve "${domain_idn}:${WEB_PORT}:${domain_ip}" \
        "http://${domain_idn}:${WEB_PORT}/.env"
    assert_success
    assert_output "403"

    run curl --silent --output /dev/null --write-out '%{http_code}' \
        --resolve "${domain_idn}:${WEB_PORT}:${domain_ip}" \
        "http://${domain_idn}:${WEB_PORT}/.env.production"
    assert_success
    assert_output "403"

    rm "$pub/.env" "$pub/.env.production" "$pub/dotenv-probe.txt"
}

@test "WEB: phpMyAdmin with Firefox User-Agent" {
    # Regression test for https://github.com/hestiacp/hestiacp/issues/5617
    # The Firefox UA matches the $ar_support_425 regex map. Before the
    # named-capture fix in phpmyadmin.inc this returned 500 (fastcgi request
    # length mismatch) instead of the login page.
    local ip
    local pma_alias="${DB_PMA_ALIAS:-phpmyadmin}"

    USER_DATA=$HESTIA/data/users/$user
    ip=$(get_real_ip "$(get_object_value 'web' 'DOMAIN' "$domain" '$IP')")

    run curl --silent --output /dev/null --write-out '%{http_code}' \
        --resolve "${domain}:80:${ip}" \
        -A 'Mozilla/5.0 (X11; Linux x86_64; rv:144.0) Gecko/20100101 Firefox/144.0' \
        "http://${domain}/${pma_alias}/"
    assert_success
    assert_output "200"
}

@test "WEB: Add web domain (duplicate)" {
    run v-add-web-domain $user $domain 198.18.0.125
    assert_failure $E_EXISTS
}

@test "WEB: Add web domain alias" {
    run v-add-web-domain-alias $user $domain v3.$domain
    assert_success
    refute_output
}

@test "WEB: Add web domain alias (duplicate)" {
    run v-add-web-domain-alias $user $domain v3.$domain
    assert_failure $E_EXISTS
}

@test "WEB: Add web domain wildcard alias" {
    run v-add-web-domain-alias $user $domain "*.$domain"
    assert_success
    refute_output
}

@test "WEB: Delete web domain wildcard alias" {
    run v-delete-web-domain-alias $user $domain "*.$domain"
    assert_success
    refute_output
}

@test "WEB: Add web domain stats" {
    run v-add-web-domain-stats $user $domain awstats
    assert_success
    refute_output
}

@test "WEB: HTTP auth uses the whole password" {
    local htpasswd="$HOMEDIR/$user/conf/web/$domain/htpasswd"
    local check='exit(password_verify($argv[1], explode(":", trim(file_get_contents($argv[2])), 2)[1]) ? 0 : 1);'

    run v-add-web-domain-httpauth $user $domain guest 'Passw0rd! 2026'
    assert_success
    run tail -n 1 "$HESTIA/data/users/$user/history.log"
    assert_output --partial "(Domain: $domain, Username: guest)"
    run $HESTIA/php/bin/php -r "$check" 'Passw0rd! 2026' "$htpasswd"
    assert_success
    run $HESTIA/php/bin/php -r "$check" 'Passw0rd!' "$htpasswd"
    assert_failure

    run v-change-web-domain-httpauth $user $domain guest 'N3wPassw0rd!2026'
    assert_success
    run tail -n 1 "$HESTIA/data/users/$user/history.log"
    assert_output --partial "(User: guest, Domain: $domain)"
    run $HESTIA/php/bin/php -r "$check" 'N3wPassw0rd!2026' "$htpasswd"
    assert_success
    run $HESTIA/php/bin/php -r "$check" 'N3wPassw' "$htpasswd"
    assert_failure

    run v-delete-web-domain-httpauth $user $domain guest
    assert_success
}

@test "WEB: Add web domain stats user" {
    skip
    run v-add-web-domain-stats-user $user $domain test m3g4p4ssw0rd
    assert_success
    refute_output
}

@test "WEB: Web domain stats user uses the whole password" {
    local htpasswd="$HOMEDIR/$user/web/$domain/stats/.htpasswd"
    local check='exit(password_verify($argv[1], explode(":", trim(file_get_contents($argv[2])), 2)[1]) ? 0 : 1);'

    run v-add-web-domain-stats-user $user $domain statsuser 'P$ssw0rd 2026' no
    assert_success
    run grep -c '^statsuser:\$6\$' "$htpasswd"
    assert_output "1"
    run $HESTIA/php/bin/php -r "$check" 'P$ssw0rd 2026' "$htpasswd"
    assert_success
    run $HESTIA/php/bin/php -r "$check" 'P$ssw0rd' "$htpasswd"
    assert_failure

    run v-delete-web-domain-stats-user $user $domain no
    assert_success
}

# The statistics directory is inside the directory of the user who owns the web
# domain, so the user can replace it or an entry inside it with a symlink at any
# time. These tests plant such a link and check that the root-run scripts refuse
# it and keep writing and removing the ordinary case as the user.

function stats_symlink_setup() {
    STATS="$HOMEDIR/$user/web/$domain/stats"
    STATS_CANARY=$(mktemp /tmp/hst-stats-canary.XXXXXX)
    printf 'canary\n' > "$STATS_CANARY"
    chmod 600 "$STATS_CANARY"
    chown root:root "$STATS_CANARY"
    rm -f "$STATS/auth.conf" "$STATS/.htaccess"
    ln -s "$STATS_CANARY" "$STATS/auth.conf"
    ln -s "$STATS_CANARY" "$STATS/.htaccess"
}

function stats_symlink_cleanup() {
    [ -n "$STATS" ] || return 0
    if [ -L "$STATS" ] && [ -d "$STATS.orig" ]; then
        rm -f "$STATS"
        mv "$STATS.orig" "$STATS"
    fi
    [ -L "$STATS/auth.conf" ] && rm -f "$STATS/auth.conf"
    [ -L "$STATS/.htaccess" ] && rm -f "$STATS/.htaccess"
    [ -L "$STATS/.htpasswd" ] && rm -f "$STATS/.htpasswd"
    [ -n "$STATS_CANARY_DIR" ] && rm -rf "$STATS_CANARY_DIR"
    [ -n "$STATS_CANARY" ] && rm -f "$STATS_CANARY"
    chmod 551 "$STATS" 2> /dev/null || true
    return 0
}

function stats_ordinary_login() {
    rm -f "$STATS/auth.conf" "$STATS/.htaccess"
    v-add-web-domain-stats-user $user $domain statsuser 'Passw0rd!2026' no
}

@test "WEB: Add web domain stats user refuses an auth file that is a symlink" {
    stats_symlink_setup
    run v-add-web-domain-stats-user $user $domain statsuser 'Passw0rd!2026' no
    assert_failure
    [ "$(cat "$STATS_CANARY")" = "canary" ]
}

@test "WEB: Add web domain stats user still writes an ordinary statistics login" {
    stats_symlink_setup
    rm -f "$STATS/auth.conf" "$STATS/.htaccess"
    run v-add-web-domain-stats-user $user $domain statsuser 'Passw0rd!2026' no
    assert_success
    grep -q '^statsuser:' "$STATS/.htpasswd"
    [ "$(stat -c '%a' "$STATS")" = "551" ]
}

@test "WEB: Add web domain stats user refuses a statistics directory that is a symlink" {
    stats_symlink_setup
    mv "$STATS" "$STATS.orig"
    ln -s /tmp "$STATS"
    run v-add-web-domain-stats-user $user $domain statsuser 'Passw0rd!2026' no
    assert_failure
}

@test "WEB: Delete web domain stats user refuses a statistics directory that is a symlink" {
    stats_symlink_setup
    stats_ordinary_login
    STATS_CANARY_DIR=$(mktemp -d /tmp/hst-stats-dir.XXXXXX)
    printf 'canary\n' > "$STATS_CANARY_DIR/.htpasswd"
    printf 'canary\n' > "$STATS_CANARY_DIR/.htaccess"
    printf 'canary\n' > "$STATS_CANARY_DIR/auth.conf"
    chown root:root "$STATS_CANARY_DIR" "$STATS_CANARY_DIR/.htpasswd" "$STATS_CANARY_DIR/.htaccess" "$STATS_CANARY_DIR/auth.conf"
    chmod 700 "$STATS_CANARY_DIR"
    mv "$STATS" "$STATS.orig"
    ln -s "$STATS_CANARY_DIR" "$STATS"
    run v-delete-web-domain-stats-user $user $domain no
    assert_failure
    [ "$(cat "$STATS_CANARY_DIR/.htpasswd")" = "canary" ]
    [ "$(cat "$STATS_CANARY_DIR/.htaccess")" = "canary" ]
    [ "$(cat "$STATS_CANARY_DIR/auth.conf")" = "canary" ]
}

@test "WEB: Delete web domain stats user still removes an ordinary statistics login" {
    stats_symlink_setup
    stats_ordinary_login
    [ -f "$STATS/.htpasswd" ]
    run v-delete-web-domain-stats-user $user $domain no
    assert_success
    [ ! -e "$STATS/.htpasswd" ]
}

@test "WEB: Delete web domain stats user unlinks a linked auth file without touching its target" {
    stats_symlink_setup
    stats_ordinary_login
    rm -f "$STATS/.htpasswd"
    ln -s "$STATS_CANARY" "$STATS/.htpasswd"
    run v-delete-web-domain-stats-user $user $domain no
    assert_success
    [ ! -e "$STATS/.htpasswd" ]
    [ "$(cat "$STATS_CANARY")" = "canary" ]
}

@test "WEB: Suspend web domain" {
    run v-suspend-web-domain $user $domain
    assert_success
    refute_output

	echo -e "<?php\necho 'Hestia Test:'.(4*3);" > $HOMEDIR/$user/web/$domain/public_html/php-test.php
    validate_web_domain $user $domain 'This site is currently suspended'
	validate_web_domain $user $domain 'This site is currently suspended' 'php-test.php'
	rm $HOMEDIR/$user/web/$domain/public_html/php-test.php

    # The suspension page is sent with 503 and Retry-After, so it is not indexed
    local domain_ip=$(get_real_ip "$(get_object_value 'web' 'DOMAIN' "$domain" '$IP')")
    run curl --silent --show-error --include --resolve "${domain}:80:${domain_ip}" "http://${domain}/some/page"
    assert_success
    assert_output --partial '503 Service'
    assert_output --partial 'Retry-After: 86400'
    assert_output --partial 'This site is currently suspended'

    # Requests go to the same log as before the suspension
    assert_file_contains "/var/log/$WEB_SYSTEM/domains/$domain.log" 'GET /some/page '
}

@test "WEB: Unsuspend web domain" {
    run v-unsuspend-web-domain $user $domain
    assert_success
    refute_output

    echo -e "<?php\necho 'Hestia Test:'.(4*3);" > $HOMEDIR/$user/web/$domain/public_html/php-test.php
    validate_web_domain $user $domain 'Hestia Test:12' 'php-test.php'
    rm $HOMEDIR/$user/web/$domain/public_html/php-test.php
}

@test "WEB: Add redirect to www.domain.com" {
    run v-add-web-domain-redirect $user $domain www.$domain 301
    assert_success
    refute_output

    run validate_headers_domain $user $domain "301"
}

@test "WEB: Delete redirect to www.domain.com" {
    run v-delete-web-domain-redirect $user $domain
    assert_success
    refute_output
}

@test "WEB: Add redirect with nginx special characters (invalid)" {
    local char
    for char in ';' '{' '}' '$' '"' "'" '\'; do
        run v-add-web-domain-redirect $user $domain "https://www.$domain/a${char}b" 301
        assert_failure $E_INVALID
        assert_output --partial "Invalid redirect"

        run v-add-web-domain-redirect $user $domain "www.$domain/a${char}b" 301
        assert_failure $E_INVALID
        assert_output --partial "Invalid redirect"
    done

    assert_file_not_exist "$HOMEDIR/$user/conf/web/$domain/nginx.conf_redirect"
}

@test "WEB: Add redirect with unsupported status code (invalid)" {
    local code
    for code in 200 404 1000 3011 abc; do
        run v-add-web-domain-redirect $user $domain www.$domain "$code"
        assert_failure $E_INVALID
        assert_output --partial "Invalid redirect code"
    done

    assert_file_not_exist "$HOMEDIR/$user/conf/web/$domain/nginx.conf_redirect"
}

@test "WEB: Enable Fast CGI Cache" {
    if [ "$WEB_SYSTEM" != "nginx" ]; then
      skip "FastCGI cache is not supported"
    fi

    run v-add-fastcgi-cache $user $domain '1m' yes
    assert_success
    refute_output
    run stat -c '%U %a' /var/cache/nginx/micro/$domain
    assert_output "www-data 700"

    echo -e "<?php\necho 'Hestia Test:'.(4*3);" > $HOMEDIR/$user/web/$domain/public_html/php-test.php
    run validate_headers_domain $user $domain "Miss"
    run validate_headers_domain $user $domain "Hit"
    rm $HOMEDIR/$user/web/$domain/public_html/php-test.php
}

@test "WEB: Disable Fast CGI Cache" {
    if [ "$WEB_SYSTEM" != "nginx" ]; then
      skip "FastCGI cache is not supported"
    fi
    run v-delete-fastcgi-cache $user $domain yes
    assert_success
    refute_output
}


@test "WEB: Generate Self signed certificate" {
    ssl=$(v-generate-ssl-cert "$domain" "info@$domain" US CA "Orange County" HestiaCP IT "mail.$domain" | tail -n1 | awk '{print $2}')
    echo $ssl;
    mv $ssl/$domain.crt /tmp/$domain.crt
    mv $ssl/$domain.key /tmp/$domain.key
}

@test "WEB: Add ssl" {
    # Use self signed certificates during last test
    run v-add-web-domain-ssl $user $domain /tmp
    assert_success
    refute_output
}

# Delete the UDP rules added for HTTP/3
function delete_http3_firewall_rules() {
    # Deleting a rule renumbers the rules after it, so look the rule up each time
    while rule=$(grep -m1 "COMMENT='HTTP3'" "$HESTIA/data/firewall/rules.conf" | grep -o "^RULE='[0-9]*'" | cut -d "'" -f 2) && [ -n "$rule" ]; do
        run v-delete-firewall-rule "$rule"
        assert_success
        refute_output
    done
    assert_file_not_contains "$HESTIA/data/firewall/rules.conf" "COMMENT='HTTP3'"

    # Same for the IPv6 firewall, when it is enabled
    local rules6="$HESTIA/data/firewall/rules6.conf"
    if [ -f "$rules6" ]; then
        while rule=$(grep -m1 "COMMENT='HTTP3'" "$rules6" | grep -o "^RULE='[0-9]*'" | cut -d "'" -f 2) && [ -n "$rule" ]; do
            run v-delete-firewall-rule-ipv6 "$rule"
            assert_success
            refute_output
        done
        assert_file_not_contains "$rules6" "COMMENT='HTTP3'"
    fi
}

@test "WEB: Enable HTTP/3" {
    if ! nginx -V 2>&1 | grep -q http_v3_module; then
        skip "nginx without http_v3_module"
    fi

    run v-add-web-domain-ssl-http3 $user $domain
    assert_success
    refute_output

    http3conf="$HOMEDIR/$user/conf/web/$domain/nginx.ssl.conf_http3"
    assert_file_exist "$http3conf"
    assert_file_contains "$http3conf" ":443 quic;"
    assert_file_contains "$http3conf" "add_header Alt-Svc 'h3=\":443\"; ma=86400' always;"

    run nginx -t
    assert_success

    run v-list-web-domain $user $domain json
    assert_output --partial '"SSL_HTTP3": "yes"'

    # Dual-stack: a QUIC listener on the IPv6 address of the domain too
    local ip6
    ip6=$(v-list-web-domain $user $domain json | grep -o '"IP6": "[^"]*"' | cut -d '"' -f 4)
    if [ -n "$ip6" ]; then
        run grep -cF "listen [$ip6]:443 quic;" "$http3conf"
        assert_output "1"
    fi

    # HTTP/3 runs over UDP
    if [ -n "$FIREWALL_SYSTEM" ]; then
        assert_file_contains "$HESTIA/data/firewall/rules.conf" "PROTOCOL='UDP' PORT='443'"
        if [ -f "$HESTIA/data/firewall/rules6.conf" ]; then
            assert_file_contains "$HESTIA/data/firewall/rules6.conf" "PROTOCOL='UDP' PORT='443'"
        fi
    fi
}

@test "WEB: Rebuild web domain" {
    run v-rebuild-web-domains $user
    assert_success
    refute_output
}

@test "WEB: HTTP/3 survives a rebuild" {
    if ! nginx -V 2>&1 | grep -q http_v3_module; then
        skip "nginx without http_v3_module"
    fi
    assert_file_contains "$HOMEDIR/$user/conf/web/$domain/nginx.ssl.conf_http3" ":443 quic;"
}

@test "WEB: HTTP/3 rebuild opens UDP 443 again" {
    if ! nginx -V 2>&1 | grep -q http_v3_module; then
        skip "nginx without http_v3_module"
    fi
    if [ -z "$FIREWALL_SYSTEM" ]; then
        skip "Firewall not enabled"
    fi

    delete_http3_firewall_rules
    run v-rebuild-web-domain $user $domain
    assert_success
    assert_file_contains "$HESTIA/data/firewall/rules.conf" "PROTOCOL='UDP' PORT='443'"
}

@test "WEB: HTTP/3 with a template that has its own QUIC listener" {
    if ! nginx -V 2>&1 | grep -q http_v3_module; then
        skip "nginx without http_v3_module"
    fi

    # A custom template with its own QUIC listener, made from the current one:
    # the proxy template with nginx + Apache, the web template with nginx only
    local tpldir change key current extra=()
    if [ -n "$PROXY_SYSTEM" ]; then
        tpldir="$HESTIA/data/templates/web/nginx"
        change="v-change-web-domain-proxy-tpl"
        key="PROXY"
        # Keep the proxy extensions of the domain
        extra=("$(v-list-web-domain $user $domain json | grep -o '"PROXY_EXT": "[^"]*"' | cut -d '"' -f 4)")
    else
        tpldir="$HESTIA/data/templates/web/nginx/php-fpm"
        change="v-change-web-domain-tpl"
        key="TPL"
    fi
    current=$(v-list-web-domain $user $domain json | grep -o "\"$key\": \"[^\"]*\"" | cut -d '"' -f 4)
    cp "$tpldir/$current.tpl" "$tpldir/quictest.tpl"
    sed -E 's/^(\s*listen\s+%ip%:%(proxy|web)_ssl_port%)\s+ssl;/&\n\1 quic;/' "$tpldir/$current.stpl" > "$tpldir/quictest.stpl"
    run grep -c "_ssl_port% quic;" "$tpldir/quictest.stpl"
    assert_output "1"

    # No second "listen ... quic" in the same server block
    run $change $user $domain quictest "${extra[@]}"
    assert_success
    assert_file_not_exist "$HOMEDIR/$user/conf/web/$domain/nginx.ssl.conf_http3"
    run nginx -t
    assert_success

    run $change $user $domain $current "${extra[@]}"
    assert_success
    assert_file_exist "$HOMEDIR/$user/conf/web/$domain/nginx.ssl.conf_http3"
    rm -f "$tpldir/quictest.tpl" "$tpldir/quictest.stpl"
}

@test "WEB: Disable HTTP/3" {
    if ! nginx -V 2>&1 | grep -q http_v3_module; then
        skip "nginx without http_v3_module"
    fi

    run v-delete-web-domain-ssl-http3 $user $domain
    assert_success
    refute_output
    assert_file_not_exist "$HOMEDIR/$user/conf/web/$domain/nginx.ssl.conf_http3"

    # A file written by the admin is kept
    echo "# custom" > "$HOMEDIR/$user/conf/web/$domain/nginx.ssl.conf_http3"
    run v-rebuild-web-domain $user $domain
    assert_success
    assert_file_contains "$HOMEDIR/$user/conf/web/$domain/nginx.ssl.conf_http3" "# custom"
    rm -f "$HOMEDIR/$user/conf/web/$domain/nginx.ssl.conf_http3"

    run v-list-web-domain $user $domain json
    assert_output --partial '"SSL_HTTP3": "no"'

    # The UDP rule is kept for other HTTP/3 domains. Remove it here so the
    # firewall tests further down see the default rule numbers.
    if [ -n "$FIREWALL_SYSTEM" ]; then
        assert_file_contains "$HESTIA/data/firewall/rules.conf" "COMMENT='HTTP3'"
        delete_http3_firewall_rules
    fi
}

@test "WEB: Dump site does not follow symlinks to root-owned files" {
    # v-dump-site runs the archiver as root in the customer's web directory.
    # A customer-owned symlink in public_html must be stored as a link, never
    # followed, or the downloadable archive would leak the target's contents
    # (e.g. /etc/shadow, mysql.conf, panel session files).
    local pub="$HOMEDIR/$user/web/$domain/public_html"
    ln -sf /etc/shadow "$pub/shadow_link"
    chown -h $user:$user "$pub/shadow_link"

    run v-dump-site $user $domain full
    assert_success
    local zip="$BACKUP/$(echo "$output" | head -1)"
    assert_file_exist "$zip"

    # The entry must be the symlink text, not the real shadow file
    run unzip -p "$zip" public_html/shadow_link
    assert_success
    assert_output "/etc/shadow"
    refute_output --partial 'root:'

    rm -f "$pub/shadow_link" "$zip"
}

@test "WEB: Dump site does not follow a symlinked public_html" {
    # public_html is inside the user owned domain directory, so the user can
    # replace it with a symlink. The archiver must not follow it as root.
    local dom_dir="$HOMEDIR/$user/web/$domain"
    mv "$dom_dir/public_html" "$dom_dir/public_html.orig"
    ln -s /etc "$dom_dir/public_html"
    chown -h $user:$user "$dom_dir/public_html"

    run v-dump-site $user $domain
    local dump_output="$output"

    # Restore before asserting so a failure doesn't break later tests
    rm -f "$dom_dir/public_html"
    mv "$dom_dir/public_html.orig" "$dom_dir/public_html"

    local zip="$BACKUP/$(echo "$dump_output" | head -1)"
    if [ -f "$zip" ]; then
        run unzip -p "$zip" shadow
        refute_output --partial 'root:'
        rm -f "$zip"
    fi
}

@test "WEB: Dump site full does not follow a swapped web directory" {
    # The root owned web directory sits in the user owned home, so the user
    # can rename it and put a symlinked domain directory in its place.
    local home="$HOMEDIR/$user"
    mv "$home/web" "$home/web.orig"
    mkdir "$home/web"
    ln -s /etc "$home/web/$domain"
    chown -h $user:$user "$home/web" "$home/web/$domain"

    run v-dump-site $user $domain full
    local dump_output="$output"

    # Restore before asserting so a failure doesn't break later tests
    rm -f "$home/web/$domain"
    rmdir "$home/web"
    mv "$home/web.orig" "$home/web"

    local zip="$BACKUP/$(echo "$dump_output" | head -1)"
    if [ -f "$zip" ]; then
        run unzip -p "$zip" shadow
        refute_output --partial 'root:'
        rm -f "$zip"
    fi
}

@test "WEB: Dump site archives files the user can read" {
    local pub="$HOMEDIR/$user/web/$domain/public_html"
    echo "dump-site-check" > "$pub/dump_check.txt"
    chown $user:$user "$pub/dump_check.txt"

    run v-dump-site $user $domain full
    assert_success
    local zip="$BACKUP/$(echo "$output" | head -1)"
    assert_file_exist "$zip"

    run unzip -p "$zip" public_html/dump_check.txt
    assert_success
    assert_output "dump-site-check"

    rm -f "$pub/dump_check.txt" "$zip"
}

@test "WEB: Use quick install app on web domain" {
    run v-quick-install-app install $user $domain Laravel
    assert_success
    refute_output
}

@test "WEB: Add web domain for ipv6 test" {
    ipv6domain="ipv6.${domain}"
    echo "ipv6domain=${ipv6domain}" >> /tmp/hestia-test-env.sh

    run v-add-web-domain $user $ipv6domain 198.18.0.125
    assert_success
    refute_output
}

@test "WEB: Change web domain ipv6 (not registered)" {
    run v-change-web-domain-ipv6 $user $ipv6domain "2001:db8:2::20" yes
    assert_failure $E_NOTEXIST

    assert_file_not_exist $HESTIA/data/ips/2001:db8:2::20
}

@test "WEB: Change web domain ipv6 (invalid format)" {
    run v-change-web-domain-ipv6 $user $ipv6domain "2001:db8:zzzz::1" yes
    assert_failure $E_INVALID
}

@test "WEB: Change web domain ipv6" {
    run v-add-sys-ip "2001:db8:2::20" 64 $interface $user
    assert_success
    refute_output

    run v-change-web-domain-ipv6 $user $ipv6domain "2001:db8:2::20" yes
    assert_success
    refute_output

    run v-list-web-domain $user $ipv6domain
    assert_success
    assert_output --partial "2001:db8:2::20"

    # Dual-stack: IPv4 and IPv6 listen directives
    assert_file_contains "$HOMEDIR/$user/conf/web/$ipv6domain/nginx.conf" "198.18.0.125:"
    assert_file_contains "$HOMEDIR/$user/conf/web/$ipv6domain/nginx.conf" "[2001:db8:2::20]:"
}

@test "WEB: Add ssl to ipv6 web domain" {
    ssl=$(v-generate-ssl-cert "$ipv6domain" "info@$ipv6domain" US CA "Orange County" HestiaCP IT | tail -n1 | awk '{print $2}')
    mv $ssl/$ipv6domain.crt /tmp/$ipv6domain.crt
    mv $ssl/$ipv6domain.key /tmp/$ipv6domain.key

    run v-add-web-domain-ssl $user $ipv6domain /tmp
    assert_success
    refute_output

    # The IPv6 listen directive keeps the ssl parameter
    run grep -E "listen +\[2001:db8:2::20\]:[0-9]+ ssl" "$HOMEDIR/$user/conf/web/$ipv6domain/nginx.ssl.conf"
    assert_success
}

@test "WEB: Remove ipv4 from dual-stack web domain" {
    run v-change-web-domain-ip $user $ipv6domain '' no
    assert_success
    refute_output

    run grep "198.18.0.125:" "$HOMEDIR/$user/conf/web/$ipv6domain/nginx.conf"
    assert_failure
    assert_file_contains "$HOMEDIR/$user/conf/web/$ipv6domain/nginx.conf" "[2001:db8:2::20]:"

    # A domain needs at least one address
    run v-change-web-domain-ipv6 $user $ipv6domain '' no
    assert_failure $E_INVALID

    run v-change-web-domain-ip $user $ipv6domain 198.18.0.125 no
    assert_success
    refute_output
    assert_file_contains "$HOMEDIR/$user/conf/web/$ipv6domain/nginx.conf" "198.18.0.125:"
}

@test "MAIL: Add domain inherits web domain ipv6" {
    run v-add-mail-domain $user $ipv6domain
    assert_success
    refute_output

    # Webmail listens on the IPv6 address of the web domain
    if [ -n "$WEBMAIL_SYSTEM" ]; then
        run grep -rl "\[2001:db8:2::20\]:" "$HOMEDIR/$user/conf/mail/$ipv6domain/"
        assert_success
    fi
}

@test "WEB: IP usage counters match complete addresses" {
    # 2001:db8:2::2 is a part of 2001:db8:2::20, which $ipv6domain still uses
    run v-add-web-domain $user "ipv6b.${domain}" 198.18.0.125
    assert_success
    refute_output

    run v-add-sys-ip "2001:db8:2::2" 64 $interface $user
    assert_success
    refute_output

    run v-change-web-domain-ipv6 $user "ipv6b.${domain}" "2001:db8:2::2" no
    assert_success
    refute_output
    assert_file_contains $HESTIA/data/ips/2001:db8:2::2 "U_SYS_USERS='$user'"

    run v-delete-web-domain $user "ipv6b.${domain}"
    assert_success
    refute_output
    assert_file_contains $HESTIA/data/ips/2001:db8:2::2 "U_SYS_USERS=''"

    run v-update-sys-ip-counters "2001:db8:2::2"
    assert_success
    assert_file_contains $HESTIA/data/ips/2001:db8:2::2 "U_WEB_DOMAINS='0'"

    run v-delete-sys-ip "2001:db8:2::2"
    assert_success
    refute_output
}

@test "WEB: Add web domain with a selected ipv6" {
    run v-add-sys-ip "2001:db8:2::3" 64 $interface $user
    assert_success
    refute_output

    run v-add-web-domain $user "ipv6c.${domain}" 198.18.0.125 yes '' '' "2001:db8:zzzz::1"
    assert_failure $E_INVALID

    run v-add-web-domain $user "ipv6c.${domain}" 198.18.0.125 yes '' '' "2001:db8:2::99"
    assert_failure $E_NOTEXIST

    # Without the argument the domain would get 2001:db8:2::20
    run v-add-web-domain $user "ipv6c.${domain}" 198.18.0.125 yes '' '' "2001:db8:2::3"
    assert_success
    refute_output
    assert_file_contains $HESTIA/data/users/$user/web.conf "DOMAIN='ipv6c.${domain}' IP='198.18.0.125' IP6='2001:db8:2::3'"
    assert_file_contains $HESTIA/data/ips/2001:db8:2::3 "U_WEB_DOMAINS='1'"
    run grep -F "[2001:db8:2::3]:" "$HOMEDIR/$user/conf/web/ipv6c.${domain}/nginx.conf"
    assert_success

    run v-delete-web-domain $user "ipv6c.${domain}"
    assert_success
    refute_output

    run v-add-web-domain $user "ipv6c.${domain}" 198.18.0.125 yes '' '' none
    assert_success
    refute_output
    assert_file_contains $HESTIA/data/users/$user/web.conf "DOMAIN='ipv6c.${domain}' IP='198.18.0.125' IP6=''"

    run v-delete-web-domain $user "ipv6c.${domain}"
    assert_success
    refute_output

    run v-delete-sys-ip "2001:db8:2::3"
    assert_success
    refute_output
}

@test "WEB: Cleanup ipv6 test domain" {
    run v-delete-mail-domain $user $ipv6domain
    assert_success
    refute_output

    run v-delete-web-domain $user $ipv6domain
    assert_success
    refute_output

    run v-delete-sys-ip "2001:db8:2::20"
    assert_success
    refute_output
}

#----------------------------------------------------------#
#                         IDN                              #
#----------------------------------------------------------#

@test "WEB: Add IDN domain UTF idn-tést.eu" {
   run v-add-web-domain $user idn-tést.eu 198.18.0.125
   assert_success
   refute_output
	 assert_file_exist /home/$user/web/idn-tést.eu/public_html/index.html
}

@test "WEB: Add IDN domain ASCII idn-tést.eu" {
   # Expected to fail due to utf exists
   run v-add-web-domain $user "xn--idn-tst-fya.eu" 198.18.0.125
   assert_failure $E_EXISTS
}


@test "WEB: Generate Self signed certificate ASCII idn-tést.eu" {
    run v-generate-ssl-cert "xn--idn-tst-fya.eu" "info@xn--idn-tst-fya.eu" US CA "Orange County" HestiaCP IT "mail.xn--idn-tst-fya.eu"
    assert_success
}


@test "WEB: Delete IDN domain idn-tést.eu" {
   run v-delete-web-domain $user idn-tést.eu
   assert_success
   refute_output
}

@test "WEB: Add IDN domain UTF bløst.рф" {
   run v-add-web-domain $user bløst.рф 198.18.0.125
   assert_success
   refute_output
}

@test "WEB: Generate Self signed certificate ASCII bløst.рф" {
    run v-generate-ssl-cert "xn--blst-hra.xn--p1ai" "info@xn--blst-hra.xn--p1ai" US CA "Orange County" HestiaCP IT "mail.xn--blst-hra.xn--p1ai"
    assert_success
}

@test "WEB: Delete IDN domain bløst.рф" {
 run v-delete-web-domain $user bløst.рф
 assert_success
 refute_output
}

#----------------------------------------------------------#
#                 Websites on an IP address                #
#----------------------------------------------------------#

function ip_https_setup() {
    ip="198.18.0.125"
    listener="/etc/nginx/conf.d/$ip.conf"
    [ "${PROXY_SYSTEM:-$WEB_SYSTEM}" = 'nginx' ] || skip "nginx is not the front end"
}

# Self-signed certificate for the website $1 with the names $2, valid for $3 days
function ip_https_cert() {
    openssl req -x509 -newkey rsa:2048 -nodes -subj "/CN=$1" -addext "subjectAltName=$2" \
        -days "${3:-30}" -keyout "/tmp/$1.key" -out "/tmp/$1.crt" 2> /dev/null
}

# Subject of the certificate that clients without SNI get
function ip_https_served() {
    sleep 1
    openssl s_client -connect "$ip:443" -noservername < /dev/null 2> /dev/null | openssl x509 -noout -subject
}

@test "IP website: CSR and self-signed certificate have an IP address as SAN" {
    dir=$(v-generate-ssl-cert 198.18.0.125 "" US CA "Orange County" HestiaCP IT "ip.$domain" | tail -n1 | awk '{print $2}')
    for file in "req:csr" "x509:crt"; do
        run openssl ${file%:*} -in "$dir/198.18.0.125.${file#*:}" -noout -text
        assert_output --partial "IP Address:198.18.0.125"
        assert_output --partial "DNS:ip.$domain"
        refute_output --regexp "CN ?= ?198"
    done
}

@test "IP website: Only the dedicated IP of the website is accepted as name" {
    ip_https_setup
    run v-add-web-domain $user 198.18.0.99 $ip
    assert_failure $E_FORBIDEN
    sed -i "s/^OWNER=.*/OWNER='admin'/" $HESTIA/data/ips/$ip
    run v-add-web-domain $user "ip.$domain" "" yes $ip
    assert_failure $E_FORBIDEN
    run v-add-web-domain-alias $user $domain $ip
    assert_failure $E_FORBIDEN
    sed -i "s/^OWNER=.*/OWNER='$user'/" $HESTIA/data/ips/$ip

    sed -i "s/^STATUS=.*/STATUS='shared'/" $HESTIA/data/ips/$ip
    run v-add-web-domain $user $ip
    assert_failure $E_FORBIDEN

    # An alias on a shared address changes nothing
    cp $HESTIA/data/users/$user/web.conf /tmp/ip-web.conf
    sed -i "/^DOMAIN='$domain' /s/ ALIAS='[^']*'/ ALIAS='$ip'/" $HESTIA/data/users/$user/web.conf
    v-restart-web no
    cp /tmp/ip-web.conf $HESTIA/data/users/$user/web.conf
    sed -i "s/^STATUS=.*/STATUS='dedicated'/" $HESTIA/data/ips/$ip
    assert_file_contains $listener "$HESTIA/ssl/certificate.crt"
    if [ -n "$PROXY_SYSTEM" ]; then
        assert_file_contains /etc/$WEB_SYSTEM/conf.d/$ip.conf "ServerName $ip"
    fi
}

@test "IP website: Serve its certificate without SNI" {
    ip_https_setup
    cp $listener /tmp/ip-listener.conf
    ip_https_cert $ip "IP:$ip"

    run v-add-web-domain $user $ip
    assert_success
    run v-add-web-domain-ssl $user $ip /tmp
    assert_success
    refute_output
    run ip_https_served
    assert_output --partial "$ip"
    run curl -sk -o /dev/null -w '%{http_code}' "https://$ip/"
    assert_output "200"

    # The address keeps its configuration when the website is rebuilt
    run v-rebuild-web-domains $user
    assert_success
    assert_file_exist $listener
    assert_file_contains $listener "$HESTIA/ssl/ip/$ip.pem"

    run v-delete-web-domain $user $ip
    assert_success
    run cmp /tmp/ip-listener.conf $listener
    assert_success
    assert_file_not_exist "$HESTIA/ssl/ip/$ip.pem"
}

@test "IP website: Alias of an IDN website, custom default certificate" {
    ip_https_setup
    mkdir -p /etc/ssl/ip-custom
    cp $HESTIA/ssl/certificate.{crt,key} /etc/ssl/ip-custom/
    sed -i "s|$HESTIA/ssl/certificate|/etc/ssl/ip-custom/certificate|" $listener
    # Another server in the same file keeps its certificate
    cat >> $listener <<CONF
server {
    listen $ip:443 ssl;
    server_name admin.$domain;
    ssl_certificate $HESTIA/ssl/certificate.crt;
    ssl_certificate_key $HESTIA/ssl/certificate.key;
}
CONF
    cp $listener /tmp/ip-custom.conf

    run v-add-web-domain $user idn-tést.eu $ip yes $ip
    assert_success
    ip_https_cert idn-tést.eu "DNS:xn--idn-tst-fya.eu,IP:$ip"
    run v-add-web-domain-ssl $user idn-tést.eu /tmp
    assert_success
    run ip_https_served
    assert_output --partial "idn-t"
    for url in "http://$ip/" "https://$ip/"; do
        run curl -sk -o /dev/null -w '%{http_code}' "$url"
        assert_output "200"
    done
    assert_file_contains $listener "^    ssl_certificate $HESTIA/ssl/certificate.crt;"

    # A config from before the address was dedicated is rebuilt with a new certificate
    sed -i "s/STATUS='dedicated'/STATUS='shared'/" $HESTIA/data/ips/$ip
    run v-rebuild-web-domain $user idn-tést.eu yes
    sed -i "s/STATUS='shared'/STATUS='dedicated'/" $HESTIA/data/ips/$ip
    run v-update-web-domain-ssl $user idn-tést.eu /tmp
    assert_success
    run curl -sk -o /dev/null -w '%{http_code}' "https://$ip/"
    assert_output "200"

    # Certificate lines that can't be replaced one by one are left alone
    sed "s|ssl_certificate_key |ssl_session_timeout 5m; &|" /tmp/ip-custom.conf > /tmp/ip-mixed.conf
    run set_ip_conf_cert /tmp/ip-mixed.conf /tmp/x.pem
    assert_failure

    # A certificate without the address can't be used for it
    ip_https_cert idn-tést.eu "DNS:xn--idn-tst-fya.eu"
    run v-update-web-domain-ssl $user idn-tést.eu /tmp
    assert_success
    run cmp /tmp/ip-custom.conf $listener
    assert_success

    run v-delete-web-domain $user idn-tést.eu
    assert_success
    cp /tmp/ip-listener.conf $listener
    rm -rf /etc/ssl/ip-custom
}

@test "IP website: The next command repairs the listener" {
    ip_https_setup
    ip_https_cert $ip "IP:$ip"
    v-add-web-domain $user $ip

    # The configuration of another website is broken
    echo "bad;" > /etc/nginx/conf.d/domains/broken.conf
    run v-add-web-domain-ssl $user $ip /tmp
    rm /etc/nginx/conf.d/domains/broken.conf
    run cmp /tmp/ip-listener.conf $listener
    assert_success
    assert_file_exist "$HOMEDIR/$user/conf/web/$ip/ssl/$ip.pem"

    # The update was interrupted
    cp /tmp/ip-listener.conf $listener
    rm -f "$HESTIA/ssl/ip/$ip.pem"
    run v-rebuild-web-domain $user $domain
    assert_success
    run ip_https_served
    assert_output --partial "$ip"
}

@test "IP website: Renew after 3 of 6 days, one day later after each failure" {
    ip_https_setup
    sed -i "/^DOMAIN='$ip' /s/LETSENCRYPT='no'/LETSENCRYPT='yes'/" $HESTIA/data/users/$user/web.conf
    USER_DATA="$HESTIA/data/users/$user"
    add_object_key 'web' 'DOMAIN' "$ip" 'LETSENCRYPT_FAIL_COUNT' 'LETSENCRYPT'
    local le="$HESTIA/bin/v-add-letsencrypt-domain"
    mv $le /tmp/le-orig
    printf '#!/bin/bash\necho "$2" >> /tmp/le-orders\n' > $le
    chmod 755 $le

    # days of validity, failures, expected orders
    for run in "5 0 0" "4 0 1" "4 1 0" "3 1 1"; do
        set -- $run
        : > /tmp/le-orders
        ip_https_cert $ip "IP:$ip" $1
        cp /tmp/$ip.crt $HESTIA/data/users/$user/ssl/$ip.crt
        update_object_value 'web' 'DOMAIN' "$ip" '$LETSENCRYPT_FAIL_COUNT' "$2"
        sleep 1 # so that less than $1 days are left
        v-update-letsencrypt-ssl || true
        echo "$run: $(grep -cxF "$ip" /tmp/le-orders)" >> /tmp/le-result
    done
    mv -f /tmp/le-orig $le
    run cat /tmp/le-result
    rm -f /tmp/le-result /tmp/le-orders
    assert_output "5 0 0: 0
4 0 1: 1
4 1 0: 0
3 1 1: 1"
}

@test "IP website: Rename it when the address changes" {
    ip_https_setup
    v-delete-web-domain $user $ip
    run v-change-sys-ip-nat $ip 203.0.113.1
    assert_success
    run v-add-web-domain $user 203.0.113.1
    assert_success
    # The old address is the beginning of the new one and of an alias
    v-add-web-domain $user "nat.$domain" 203.0.113.1 yes "203.0.113.12,*.nat.$domain"
    run v-change-sys-ip-nat $ip 203.0.113.10
    assert_success
    assert_file_contains $HESTIA/data/users/$user/web.conf "^DOMAIN='nat.$domain' IP='203.0.113.10' .* ALIAS='[^']*[*].nat.$domain[,']"
    assert_file_contains $HESTIA/data/users/$user/web.conf "^DOMAIN='nat.$domain' .* ALIAS='[^']*203.0.113.12[,']"
    v-delete-web-domain $user "nat.$domain"
    assert_file_contains $HESTIA/data/users/$user/web.conf "^DOMAIN='203.0.113.10' IP='203.0.113.10' "

    # A suspended website can't be renamed, that must not stop the change
    v-suspend-web-domain $user 203.0.113.10
    run v-change-sys-ip-nat $ip ""
    assert_success
    assert_file_contains $HESTIA/data/users/$user/web.conf "^DOMAIN='203.0.113.10' IP='$ip' "
    run nginx -t
    assert_success

    v-unsuspend-web-domain $user 203.0.113.10
    run v-delete-web-domain $user 203.0.113.10
    assert_success
}

@test "IP website: Restore and change of owner" {
    ip_https_setup
    run v-add-user iptest "$userpass2" iptest@hestiacp.com
    assert_success
    run v-add-sys-ip 198.18.0.126 255.255.255.255 $interface iptest
    assert_success

    # The new owner can't have the alias
    v-add-web-domain $user "own.$domain" $ip yes "*.own.$domain,$ip"
    cd $BATS_TEST_TMPDIR
    touch "x.own.$domain"
    run v-change-domain-owner "own.$domain" iptest
    assert_output --partial "Removing alias $ip"
    assert_file_contains $HESTIA/data/users/iptest/web.conf "ALIAS='[*].own.$domain'"

    ip="198.18.0.126"
    ip_https_cert $ip "IP:$ip"
    v-add-web-domain iptest $ip
    v-add-web-domain-ssl iptest $ip /tmp
    sed -i "s/^STATUS=.*/STATUS='shared'/" $HESTIA/data/ips/198.18.0.125
    v-add-web-domain iptest "zip.$domain" $ip yes 198.18.0.125
    run v-backup-user iptest
    assert_success
    backup=$(basename "$(ls /backup/iptest.*.tar | tail -n1)")

    # Restoring another website, or no website, leaves it alone
    for web in "zip.$domain" no; do
        run v-restore-user iptest "$backup" "$web" no no no no no yes
        assert_success
        run ip_https_served
        assert_output --partial "$ip"
    done

    # The address now belongs to another user
    v-delete-web-domain iptest $ip
    v-delete-web-domain iptest "zip.$domain"
    sed -i "s/^OWNER=.*/OWNER='$user'/" $HESTIA/data/ips/$ip
    run v-restore-user iptest "$backup"
    assert_success
    assert_output --partial "Skipping $ip"
    # The alias on a shared address stays
    assert_file_contains $HESTIA/data/users/iptest/web.conf "^DOMAIN='zip.$domain' .* ALIAS='198.18.0.125'"
    sed -i "s/^STATUS=.*/STATUS='dedicated'/" $HESTIA/data/ips/198.18.0.125
    run v-list-web-domains iptest plain
    assert_output --partial "zip.$domain"
    refute_line --regexp "^$ip"

    sed -i "s/^OWNER=.*/OWNER='iptest'/" $HESTIA/data/ips/$ip
    run v-delete-user iptest yes
    assert_success
    run v-delete-sys-ip $ip
    assert_success
    rm -f /backup/iptest.*
}

#----------------------------------------------------------#
#                      MULTIPHP                            #
#----------------------------------------------------------#

@test "Multiphp: Default php Backend version" {
    def_phpver=$(multiphp_default_version)
    multi_domain="multiphp.${domain}"

    run v-add-web-domain $user $multi_domain 198.18.0.125
    assert_success
    refute_output

    echo -e "<?php\necho PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
    validate_web_domain $user $multi_domain "$def_phpver" 'php-test.php'
    rm "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"

}

@test "Multiphp: Change backend version - PHP v5.6" {
    test_phpver='5.6'
    multi_domain="multiphp.${domain}"

    if [ ! -d "/etc/php/${test_phpver}/fpm/pool.d/" ]; then
        skip "PHP ${test_phpver} not installed"
    fi

    run v-change-web-domain-backend-tpl $user $multi_domain 'PHP-5_6' 'yes'
    assert_success
    refute_output

    # Changing web backend will create a php-fpm pool config in the corresponding php folder
    assert_file_exist "/etc/php/${test_phpver}/fpm/pool.d/${multi_domain}.conf"

    # A single php-fpm pool config file must be present
    num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
    assert_equal "$num_fpm_config_files" '1'

    echo -e "<?php\necho 'hestia-multiphptest:'.PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
    validate_web_domain $user $multi_domain "hestia-multiphptest:$test_phpver" 'php-test.php'
    rm "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
}

@test "Multiphp: Change backend version - PHP v7.0" {
    test_phpver='7.0'
    multi_domain="multiphp.${domain}"

    if [ ! -d "/etc/php/${test_phpver}/fpm/pool.d/" ]; then
        skip "PHP ${test_phpver} not installed"
    fi

    run v-change-web-domain-backend-tpl $user $multi_domain 'PHP-7_0' 'yes'
    assert_success
    refute_output

    # Changing web backend will create a php-fpm pool config in the corresponding php folder
    assert_file_exist "/etc/php/${test_phpver}/fpm/pool.d/${multi_domain}.conf"

    # A single php-fpm pool config file must be present
    num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
    assert_equal "$num_fpm_config_files" '1'

    echo -e "<?php\necho 'hestia-multiphptest:'.PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
    validate_web_domain $user $multi_domain "hestia-multiphptest:$test_phpver" 'php-test.php'
    rm "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
}

@test "Multiphp: Change backend version - PHP v7.1" {
    test_phpver='7.1'
    multi_domain="multiphp.${domain}"

    if [ ! -d "/etc/php/${test_phpver}/fpm/pool.d/" ]; then
        skip "PHP ${test_phpver} not installed"
    fi

    run v-change-web-domain-backend-tpl $user $multi_domain 'PHP-7_1' 'yes'
    assert_success
    refute_output

    # Changing web backend will create a php-fpm pool config in the corresponding php folder
    assert_file_exist "/etc/php/${test_phpver}/fpm/pool.d/${multi_domain}.conf"

    # A single php-fpm pool config file must be present
    num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
    assert_equal "$num_fpm_config_files" '1'

    echo -e "<?php\necho 'hestia-multiphptest:'.PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
    validate_web_domain $user $multi_domain "hestia-multiphptest:$test_phpver" 'php-test.php'
    rm "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
}

@test "Multiphp: Change backend version - PHP v7.2" {
    test_phpver='7.2'
    multi_domain="multiphp.${domain}"

    if [ ! -d "/etc/php/${test_phpver}/fpm/pool.d/" ]; then
        skip "PHP ${test_phpver} not installed"
    fi

    run v-change-web-domain-backend-tpl $user $multi_domain 'PHP-7_2' 'yes'
    assert_success
    refute_output

    # Changing web backend will create a php-fpm pool config in the corresponding php folder
    assert_file_exist "/etc/php/${test_phpver}/fpm/pool.d/${multi_domain}.conf"

    # A single php-fpm pool config file must be present
    num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
    assert_equal "$num_fpm_config_files" '1'

    echo -e "<?php\necho 'hestia-multiphptest:'.PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
    validate_web_domain $user $multi_domain "hestia-multiphptest:$test_phpver" 'php-test.php'
    rm "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
}

@test "Multiphp: Change backend version - PHP v7.3" {
    test_phpver='7.3'
    multi_domain="multiphp.${domain}"

    if [ ! -d "/etc/php/${test_phpver}/fpm/pool.d/" ]; then
        skip "PHP ${test_phpver} not installed"
    fi

    run v-change-web-domain-backend-tpl $user $multi_domain 'PHP-7_3' 'yes'
    assert_success
    refute_output

    # Changing web backend will create a php-fpm pool config in the corresponding php folder
    assert_file_exist "/etc/php/${test_phpver}/fpm/pool.d/${multi_domain}.conf"

    # A single php-fpm pool config file must be present
    num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
    assert_equal "$num_fpm_config_files" '1'

    echo -e "<?php\necho 'hestia-multiphptest:'.PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
    validate_web_domain $user $multi_domain "hestia-multiphptest:$test_phpver" 'php-test.php'
    rm "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
}

@test "Multiphp: Change backend version - PHP v7.4" {
    test_phpver='7.4'
    multi_domain="multiphp.${domain}"

    if [ ! -d "/etc/php/${test_phpver}/fpm/pool.d/" ]; then
        skip "PHP ${test_phpver} not installed"
    fi

    run v-change-web-domain-backend-tpl $user $multi_domain 'PHP-7_4' 'yes'
    assert_success
    refute_output

    # Changing web backend will create a php-fpm pool config in the corresponding php folder
    assert_file_exist "/etc/php/${test_phpver}/fpm/pool.d/${multi_domain}.conf"

    # A single php-fpm pool config file must be present
    num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
    assert_equal "$num_fpm_config_files" '1'

    echo -e "<?php\necho 'hestia-multiphptest:'.PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
    validate_web_domain $user $multi_domain "hestia-multiphptest:$test_phpver" 'php-test.php'
    rm "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
}

@test "Multiphp: Change backend version - PHP v8.0" {
    test_phpver='8.0'
    multi_domain="multiphp.${domain}"

    if [ ! -d "/etc/php/${test_phpver}/fpm/pool.d/" ]; then
        skip "PHP ${test_phpver} not installed"
    fi

    run v-change-web-domain-backend-tpl $user $multi_domain 'PHP-8_0' 'yes'
    assert_success
    refute_output

    # Changing web backend will create a php-fpm pool config in the corresponding php folder
    assert_file_exist "/etc/php/${test_phpver}/fpm/pool.d/${multi_domain}.conf"

    # A single php-fpm pool config file must be present
    num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
    assert_equal "$num_fpm_config_files" '1'

    echo -e "<?php\necho 'hestia-multiphptest:'.PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
    validate_web_domain $user $multi_domain "hestia-multiphptest:$test_phpver" 'php-test.php'
    rm $HOMEDIR/$user/web/$multi_domain/public_html/php-test.php
}

@test "Multiphp: Change backend version - PHP v8.1" {
    test_phpver='8.1'
    multi_domain="multiphp.${domain}"

    if [ ! -d "/etc/php/${test_phpver}/fpm/pool.d/" ]; then
        skip "PHP ${test_phpver} not installed"
    fi

    run v-change-web-domain-backend-tpl $user $multi_domain 'PHP-8_1' 'yes'
    assert_success
    refute_output

    # Changing web backend will create a php-fpm pool config in the corresponding php folder
    assert_file_exist "/etc/php/${test_phpver}/fpm/pool.d/${multi_domain}.conf"

    # A single php-fpm pool config file must be present
    num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
    assert_equal "$num_fpm_config_files" '1'

    echo -e "<?php\necho 'hestia-multiphptest:'.PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
    validate_web_domain $user $multi_domain "hestia-multiphptest:$test_phpver" 'php-test.php'
    rm $HOMEDIR/$user/web/$multi_domain/public_html/php-test.php
}

@test "Multiphp: Change backend version - PHP v8.2" {
	test_phpver='8.2'
	multi_domain="multiphp.${domain}"

	if [ ! -d "/etc/php/${test_phpver}/fpm/pool.d/" ]; then
		skip "PHP ${test_phpver} not installed"
	fi

	run v-change-web-domain-backend-tpl $user $multi_domain 'PHP-8_2' 'yes'
	assert_success
	refute_output

	# Changing web backend will create a php-fpm pool config in the corresponding php folder
	assert_file_exist "/etc/php/${test_phpver}/fpm/pool.d/${multi_domain}.conf"

	# A single php-fpm pool config file must be present
	num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
	assert_equal "$num_fpm_config_files" '1'

	echo -e "<?php\necho 'hestia-multiphptest:'.PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
	validate_web_domain $user $multi_domain "hestia-multiphptest:$test_phpver" 'php-test.php'
	rm $HOMEDIR/$user/web/$multi_domain/public_html/php-test.php
}

@test "Multiphp: Change backend version - default" {
	def_phpver=$(multiphp_default_version)
	multi_domain="multiphp.${domain}"

	run v-change-web-domain-backend-tpl $user $multi_domain 'default' 'yes'
	assert_success
	refute_output

	# Changing web backend to default must create the pool config in the default php folder
	assert_file_exist "/etc/php/${def_phpver}/fpm/pool.d/${multi_domain}.conf"

	# A single php-fpm pool config file must be present
	num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
	assert_equal "$num_fpm_config_files" '1'

	echo -e "<?php\necho 'hestia-multiphptest:'.PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;" > "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
	validate_web_domain $user $multi_domain "hestia-multiphptest:$def_phpver" 'php-test.php'
	rm "$HOMEDIR/$user/web/$multi_domain/public_html/php-test.php"
}

@test "Multiphp: Cleanup" {
    multi_domain="multiphp.${domain}"

    run v-delete-web-domain $user $multi_domain 'yes'
    assert_success
    refute_output

    # No php-fpm pool config file must be present
    num_fpm_config_files="$(find -L /etc/php/ -name "${multi_domain}.conf" | wc -l)"
    assert_equal "$num_fpm_config_files" '0'
}


#----------------------------------------------------------#
#                     CUSTOM DOCROOT                       #
#----------------------------------------------------------#

@test "Docroot: Self Subfolder" {
    docroot1_domain="docroot1.${domain}"

    run v-add-web-domain $user $docroot1_domain 198.18.0.125
    assert_success
    refute_output

    run v-add-fs-directory $user "$HOMEDIR/$user/web/$docroot1_domain/public_html/public/"
    assert_success
    refute_output

    run v-change-web-domain-docroot $user "$docroot1_domain" "$docroot1_domain" "/public"
    assert_success
    refute_output

    echo -e '<?php\necho "self-sub-".$_SERVER["HTTP_HOST"];' > "$HOMEDIR/$user/web/$docroot1_domain/public_html/public/php-test.php"
    validate_web_domain $user $docroot1_domain "self-sub-${docroot1_domain}" 'php-test.php'
    rm "$HOMEDIR/$user/web/$docroot1_domain/public_html/public/php-test.php"
}

@test "Docroot: Self Subfolder with parent PHP root and backend rebuild" {
    docroot1_domain="docroot1.${domain}"

    run v-change-web-domain-docroot $user "$docroot1_domain" "$docroot1_domain" "/public" "yes"
    assert_success
    refute_output

    USER_DATA=$HESTIA/data/users/$user
    run get_object_value 'web' 'DOMAIN' "$docroot1_domain" '$CUSTOM_PHPROOT'
    assert_success
    assert_output "$HOMEDIR/$user/web/$docroot1_domain/public_html"

    # Older versions stored the PHP root with a trailing slash
    update_object_value 'web' 'DOMAIN' "$docroot1_domain" '$CUSTOM_PHPROOT' "$HOMEDIR/$user/web/$docroot1_domain/public_html/"

    run v-rebuild-web-domain $user "$docroot1_domain"
    assert_success
    refute_output

    run grep -h "open_basedir" $(find -L /etc/php/ -name "$docroot1_domain.conf")
    assert_success
    assert_output --partial "/$docroot1_domain/public_html:"

    run v-change-web-domain-backend-tpl $user "$docroot1_domain" "default" "yes"
    assert_success
    refute_output

    run grep -h "open_basedir" $(find -L /etc/php/ -name "$docroot1_domain.conf")
    assert_success
    assert_output --partial "/$docroot1_domain/public_html:"

    echo "parent-ok" > "$HOMEDIR/$user/web/$docroot1_domain/public_html/parent-test.txt"
    echo -e '<?php\necho "self-phproot-".$_SERVER["HTTP_HOST"]."-".trim(file_get_contents(__DIR__."/../parent-test.txt"));' > "$HOMEDIR/$user/web/$docroot1_domain/public_html/public/php-test.php"
    validate_web_domain $user $docroot1_domain "self-phproot-${docroot1_domain}-parent-ok" 'php-test.php'
    rm "$HOMEDIR/$user/web/$docroot1_domain/public_html/public/php-test.php" "$HOMEDIR/$user/web/$docroot1_domain/public_html/parent-test.txt"
}

@test "Docroot: Other domain subfolder" {
    docroot1_domain="docroot1.${domain}"
    docroot2_domain="docroot2.${domain}"

    run v-add-web-domain $user $docroot2_domain 198.18.0.125
    assert_success
    refute_output

    run v-add-fs-directory $user "$HOMEDIR/$user/web/$docroot2_domain/public_html/public/"
    assert_success
    refute_output

    run v-change-web-domain-docroot $user "$docroot1_domain" "$docroot2_domain" "/public"
    assert_success
    refute_output

    echo -e '<?php\necho "doc2-sub-".$_SERVER["HTTP_HOST"];' > "$HOMEDIR/$user/web/$docroot2_domain/public_html/public/php-test.php"
    validate_web_domain $user $docroot1_domain "doc2-sub-${docroot1_domain}" 'php-test.php'
    rm "$HOMEDIR/$user/web/$docroot2_domain/public_html/public/php-test.php"
}

@test "Docroot: Other domain root folder" {
    docroot1_domain="docroot1.${domain}"
    docroot2_domain="docroot2.${domain}"

    run v-change-web-domain-docroot $user "$docroot1_domain" "$docroot2_domain"
    assert_success
    refute_output

    USER_DATA=$HESTIA/data/users/$user
    run get_object_value 'web' 'DOMAIN' "$docroot1_domain" '$CUSTOM_DOCROOT'
    assert_success
    assert_output "$HOMEDIR/$user/web/$docroot2_domain/public_html"

    run get_object_value 'web' 'DOMAIN' "$docroot1_domain" '$CUSTOM_PHPROOT'
    assert_success
    assert_output "$HOMEDIR/$user/web/$docroot2_domain/public_html"

    echo "private-ok" > "$HOMEDIR/$user/web/$docroot2_domain/private/private-test.txt"
    echo -e '<?php\necho "doc2-root-".$_SERVER["HTTP_HOST"]."-".trim(file_get_contents(__DIR__."/../private/private-test.txt"));' > "$HOMEDIR/$user/web/$docroot2_domain/public_html/php-test.php"
    validate_web_domain $user $docroot1_domain "doc2-root-${docroot1_domain}-private-ok" 'php-test.php'

    run v-change-web-domain-backend-tpl $user "$docroot1_domain" "default" "yes"
    assert_success
    refute_output

    validate_web_domain $user $docroot1_domain "doc2-root-${docroot1_domain}-private-ok" 'php-test.php'
    rm "$HOMEDIR/$user/web/$docroot2_domain/public_html/php-test.php" "$HOMEDIR/$user/web/$docroot2_domain/private/private-test.txt"
}

@test "Docroot: Reset" {
    docroot1_domain="docroot1.${domain}"

    run v-change-web-domain-docroot $user "$docroot1_domain" "default"
    assert_success
    refute_output

    echo -e '<?php\necho "doc1-root-".$_SERVER["HTTP_HOST"];' > "$HOMEDIR/$user/web/$docroot1_domain/public_html/php-test.php"
    validate_web_domain $user $docroot1_domain "doc1-root-${docroot1_domain}" 'php-test.php'
    rm "$HOMEDIR/$user/web/$docroot1_domain/public_html/php-test.php"
}

@test "Docroot: Reject a directory name with config-breaking characters" {
    docroot1_domain="docroot1.${domain}"
    local evil='x;}}} log_format hpwn escape=none $http_x_hpwn;#'
    local evildir="$HOMEDIR/$user/web/$docroot1_domain/public_html/$evil"

    mkdir -p "$evildir"
    run v-change-web-domain-docroot $user "$docroot1_domain" "$docroot1_domain" "/$evil"
    assert_failure
    # The payload must never reach the web server config
    refute grep -rqF 'log_format hpwn' /etc/nginx /usr/local/hestia/data/users/$user
    rm -rf "$evildir"
}

@test "Docroot: Reject a clean symlink that resolves to a config-breaking path" {
    # Reproduces GHSA: the typed name is clean, but readlink -e resolves the
    # symlink to a directory chain whose component names break out of the
    # nginx `root %docroot%;` directive.
    docroot1_domain="docroot1.${domain}"
    local pub="$HOMEDIR/$user/web/$docroot1_domain/public_html"
    local evil='x;}}} log_format hpwn escape=none $http_x_hpwn; server{listen 198.18.0.125:80;server_name hpwn.test;access_log /etc/cron.d/hpwn hpwn;location /{location ~* x{#'

    mkdir -p "$pub/$evil"
    ln -sfn "$pub/$evil" "$pub/lnk"
    chown -h $user:$user "$pub/lnk"

    run v-change-web-domain-docroot $user "$docroot1_domain" "$docroot1_domain" "/lnk"
    assert_failure

    # Neither the stored config nor the generated nginx config may carry it,
    # and no cron drop must have been written
    run get_object_value 'web' 'DOMAIN' "$docroot1_domain" '$CUSTOM_DOCROOT'
    refute_output --partial 'log_format'
    refute grep -rqF 'log_format hpwn' /etc/nginx
    assert_file_not_exist /etc/cron.d/hpwn

    rm -f "$pub/lnk"
    rm -rf "$pub/$evil"
}

@test "Docroot: Cleanup" {
    docroot1_domain="docroot1.${domain}"
    docroot2_domain="docroot2.${domain}"

    run v-delete-web-domain $user $docroot1_domain
    assert_success
    refute_output

    run v-delete-web-domain $user $docroot2_domain
    assert_success
    refute_output
}

#----------------------------------------------------------#
#                         DNS                              #
#----------------------------------------------------------#

@test "DNS: Add domain" {
    run v-add-dns-domain $user $domain 198.18.0.125
    assert_success
    refute_output
}

@test "DNS: Add domain (duplicate)" {
    run v-add-dns-domain $user $domain 198.18.0.125
    assert_failure $E_EXISTS
}

@test "DNS: Add domain record" {
    run v-add-dns-record $user $domain test A 198.18.0.125 '' 30
    assert_success
    refute_output
}

@test "DNS: Add domain record *.domain.com" {
    run v-add-dns-record $user $domain '*' A 198.18.0.125 '' 40
    assert_success
    refute_output
}

@test "DNS: Add domain record *.domain.com with ID 0" {
		run v-add-dns-record $user $domain '*' A 198.18.0.125 '' 0
		assert_failure $E_INVALID
}

@test "DNS: Change DNS record" {
  run v-change-dns-record $user $domain 30 test A 198.18.0.125 "" "" 1500
  assert_success
  refute_output
}

@test "DNS: Change DNS record (no update)" {
  run v-change-dns-record $user $domain 30 test A 198.18.0.125 "" "" 1500
  assert_failure $E_EXSIST
}

@test "DNS: Change DNS record id" {
  run v-change-dns-record-id $user $domain 30 31
  assert_success
  refute_output
  # Change back
  run v-change-dns-record-id $user $domain 31 30
}

@test "DNS: Change DNS record id (no update)" {
  run v-change-dns-record-id  $user $domain 30 30
  assert_failure $E_EXSIST
}

@test "DNS: Delete domain record" {
    run v-delete-dns-record $user $domain 30
    assert_success
    refute_output
}

@test "DNS: Delete missing domain record" {
    run v-delete-dns-record $user $domain 30
    assert_failure $E_NOTEXIST
}

@test "DNS: Change domain expire date" {
    run v-change-dns-domain-exp $user $domain 2020-01-01
    assert_success
    refute_output
}

@test "DNS: Add domain record MX" {
    run v-add-dns-record $user $domain '@' MX mx.hestiacp.com  '' 50
    assert_success
    refute_output

    assert_file_contains "$HOMEDIR/$user/conf/dns/${domain}.db" "mx.hestiacp.com."

    run v-change-dns-record $user $domain 50 '@' MX mx.hestia.com
    assert_success
    refute_output

    assert_file_contains "$HOMEDIR/$user/conf/dns/${domain}.db" "mx.hestia.com."

    run v-delete-dns-record $user $domain 50
    assert_success
    refute_output
}

@test "DNS: Add domain record NS" {
    run v-delete-dns-record $user $domain 50
    run v-add-dns-record $user $domain '@' NS mx.hestiacp.com  '' 50
    assert_success
    refute_output

    assert_file_contains "$HOMEDIR/$user/conf/dns/${domain}.db" "mx.hestiacp.com."

    run v-change-dns-record $user $domain 50 '@' NS mx.hestia.com
    assert_success
    refute_output

    assert_file_contains "$HOMEDIR/$user/conf/dns/${domain}.db" "mx.hestia.com."

    run v-delete-dns-record $user $domain 50
    assert_success
    refute_output
}

@test "DNS: Add domain record SRV" {
    run v-delete-dns-record $user $domain 50
    run v-add-dns-record $user $domain '_test_domain' SRV '10 5 443 mx.hestiacp.com'  '' 50
    assert_success
    refute_output

    assert_file_contains "$HOMEDIR/$user/conf/dns/${domain}.db" "mx.hestiacp.com."

    run v-change-dns-record $user $domain 50 '_test.domain' SRV '10 5 443 mx.hestia.com'
    assert_success
    refute_output

    assert_file_contains "$HOMEDIR/$user/conf/dns/${domain}.db" "mx.hestia.com."

    run v-delete-dns-record $user $domain 50
    assert_success
    refute_output
}

@test "DNS: Add domain record CNAME" {
    run v-delete-dns-record $user $domain 50
    run v-add-dns-record $user $domain 'mail' CNAME mx.hestiacp.com '' 50
    assert_failure $E_INVALID

    run v-add-dns-record $user $domain 'cname-test' CNAME mx.hestiacp.com '' 50
    assert_success
    refute_output

    assert_file_contains "$HOMEDIR/$user/conf/dns/${domain}.db" "mx.hestiacp.com."

    run v-add-dns-record $user $domain 'cname-test' A "$ip"
    assert_failure $E_INVALID

    run v-change-dns-record $user $domain 50 'mail' CNAME mx.hestia.com
    assert_failure $E_INVALID

    run v-change-dns-record $user $domain 50 'MAIL' cname mx.hestia.com
    assert_failure $E_INVALID

    run v-change-dns-record $user $domain 50 'cname-test' CNAME mx.hestia.com
    assert_success
    refute_output

    assert_file_contains "$HOMEDIR/$user/conf/dns/${domain}.db" "mx.hestia.com."

    run v-delete-dns-record $user $domain 50
    assert_success
    refute_output
}

@test "DNS: Add domain record AAAA" {
    run v-delete-dns-record $user $domain 50
    run v-add-dns-record $user $domain 'ipv6test' AAAA '2001:db8::1' '' 50
    assert_success
    refute_output

    assert_file_contains "$HESTIA/data/users/$user/dns/${domain}.conf" "RECORD='ipv6test' TYPE='AAAA' PRIORITY='' VALUE='2001:db8::1'"

    run v-change-dns-record $user $domain 50 'ipv6test' AAAA '2001:db8::2'
    assert_success
    refute_output

    assert_file_contains "$HESTIA/data/users/$user/dns/${domain}.conf" "RECORD='ipv6test' TYPE='AAAA' PRIORITY='' VALUE='2001:db8::2'"

    run v-delete-dns-record $user $domain 50
    assert_success
    refute_output
}

@test "DNS: Add domain record AAAA (invalid value)" {
    run v-delete-dns-record $user $domain 50
    run v-add-dns-record $user $domain 'ipv6test' AAAA 'not-an-ipv6' '' 50
    assert_failure $E_INVALID
}

@test "DNS: Add domain with ipv6 generates AAAA records" {
    ipv6dnsdomain="ipv6dnstest.com"
    echo "ipv6dnsdomain=${ipv6dnsdomain}" >> /tmp/hestia-test-env.sh

    run v-add-dns-domain $user $ipv6dnsdomain 198.18.0.125 '' '' '' '' '' '' '' '' '' '' '2001:db8:3::1'
    assert_success
    refute_output

    assert_file_contains "$HESTIA/data/users/$user/dns/${ipv6dnsdomain}.conf" "RECORD='@' TYPE='AAAA' PRIORITY='' VALUE='2001:db8:3::1'"
    assert_file_contains "$HESTIA/data/users/$user/dns.conf" "DOMAIN='${ipv6dnsdomain}' IP='198.18.0.125' IP6='2001:db8:3::1'"

    # No AAAA records next to CNAME records (www, ftp) and for the mail exchanger
    run grep -E "RECORD='(www|ftp|mail)' TYPE='AAAA'" "$HESTIA/data/users/$user/dns/${ipv6dnsdomain}.conf"
    assert_failure
}

@test "DNS: Change domain template keeps AAAA records" {
    run v-change-dns-domain-tpl $user $ipv6dnsdomain default
    assert_success

    assert_file_contains "$HESTIA/data/users/$user/dns/${ipv6dnsdomain}.conf" "RECORD='@' TYPE='AAAA' PRIORITY='' VALUE='2001:db8:3::1'"
}

@test "DNS: Change domain ipv6" {
    run v-change-dns-domain-ipv6 $user $ipv6dnsdomain '2001:db8:3::2'
    assert_success
    refute_output

    assert_file_contains "$HESTIA/data/users/$user/dns/${ipv6dnsdomain}.conf" "RECORD='@' TYPE='AAAA' PRIORITY='' VALUE='2001:db8:3::2'"

    run v-change-dns-domain-ipv6 $user $ipv6dnsdomain ''
    assert_success
    refute_output

    run grep "TYPE='AAAA'" "$HESTIA/data/users/$user/dns/${ipv6dnsdomain}.conf"
    assert_failure

    run v-change-dns-domain-ipv6 $user $ipv6dnsdomain '2001:db8:3::1'
    assert_success
    refute_output

    assert_file_contains "$HESTIA/data/users/$user/dns/${ipv6dnsdomain}.conf" "RECORD='@' TYPE='AAAA' PRIORITY='' VALUE='2001:db8:3::1'"
}

@test "DNS: Remove and add ipv4 of a dual-stack zone" {
    run v-change-dns-domain-ip $user $ipv6dnsdomain ''
    assert_success
    refute_output

    # Names with an AAAA record lose their A record, the mail exchanger and
    # the SPF record keep the IPv4 address of the server
    run grep "RECORD='@' TYPE='A' " "$HESTIA/data/users/$user/dns/${ipv6dnsdomain}.conf"
    assert_failure
    assert_file_contains "$HESTIA/data/users/$user/dns/${ipv6dnsdomain}.conf" "RECORD='mail' TYPE='A' PRIORITY='' VALUE='198.18.0.125'"
    assert_file_contains "$HESTIA/data/users/$user/dns/${ipv6dnsdomain}.conf" "ip4:198.18.0.125"

    run v-change-dns-domain-ip $user $ipv6dnsdomain 198.18.0.125
    assert_success
    refute_output

    assert_file_contains "$HESTIA/data/users/$user/dns/${ipv6dnsdomain}.conf" "RECORD='@' TYPE='A' PRIORITY='' VALUE='198.18.0.125'"
}

@test "DNS: Cleanup ipv6 dns domain" {
    run v-delete-dns-domain $user $ipv6dnsdomain
    assert_success
    refute_output
}

@test "DNS: Check txt dns records type1" {
    [ -z "$DNS_SYSTEM" ] && skip

    run v-delete-dns-record $user $domain 50

    record1_in='v=DMARC1; p=quarantine; pct=100'
    record2_in='v=DMARC1; p=quarantine; pct=90'

    record1_out='"v=DMARC1; p=quarantine; pct=100"'
    record2_in='"v=DMARC1; p=quarantine; pct=90"'

    # Test Create
    run v-add-dns-record $user $domain 'test-long-txt' 'TXT' "$record1_in" '' 50
    assert_success
    refute_output

    assert_file_contains "$HOMEDIR/$user/conf/dns/${domain}.db" "$record1_out"

    # Test Edit
    run v-change-dns-record $user $domain 50 'test-long-txt' 'TXT' "$record2_in"
    assert_success
    refute_output

    assert_file_contains "$HOMEDIR/$user/conf/dns/${domain}.db" "$record2_out"

    # Test Cleanup
    run v-delete-dns-record $user $domain 50
    assert_success
    refute_output
}

@test "DNS: Check txt dns records type2" {
    [ -z "$DNS_SYSTEM" ] && skip

    run v-delete-dns-record $user $domain 50

    record3_in='k=rsa; p=MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA4+VEVsoTbl6tYLJlhozqAGju3IgpSVdBAS5LMyzpHP8/L0/PlyVRJnm2xECjVk3DRqCmelyIvmraw1VtFz2aH6DRlDhHsZghj1DmGhwN+7NkwIb4hEvmytMVAz1WyiLH6Rm6Iemm/ZCt1RhrAMUYLxHA9mJgky76YCcf8/cX35xC+1vd4a5U6YofAZeVP9DBvVgQ8ung4gVrOrQrXkU8QfVNAoXz5pfJo74GB7woIBFhZXsU6SKho7KnzT5inVCIOtWp7L5hyEnbySWQPHT2vAMCCAe2AY/Vv0N3HW14o8P3b4A6OU920wFB2kA7pkQNzO5OwH+HSttwG0PaIiQxYQIDAQAB'
    record3_out='"k=rsa; p=MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA4+VEVsoTbl6tYLJlhozqAGju3IgpSVdBAS5LMyzpHP8/L0/PlyVRJnm2xECjVk3DRqCmelyIvmraw1VtFz2aH6DRlDhHsZghj1DmGhwN+7NkwIb4hEvmytMVAz1WyiLH6Rm6Iemm/ZCt1RhrAMUYLxHA9mJgky76YCcf8/cX35xC+1vd4a5U6YofAZeVP9DBvVgQ8ung4g""VrOrQrXkU8QfVNAoXz5pfJo74GB7woIBFhZXsU6SKho7KnzT5inVCIOtWp7L5hyEnbySWQPHT2vAMCCAe2AY/Vv0N3HW14o8P3b4A6OU920wFB2kA7pkQNzO5OwH+HSttwG0PaIiQxYQIDAQAB"'

    record4_in='k=rsa; p=MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA4+VEVsoTbl6tYLJlhozqAGju3IgpSVdBAS5LMyzpHP8/L0/PlyVRJnm2xECjVk3DRqCmelyIvmraw1VtFz2aH6DRlDhHsZghj1DmGhwN+7NkwIb4hEvmytMVAz1WyiLH6Rm6Iemm/ZCt1RhrAMUYLxHA9mJgky76YCcf8/cX35xC+1vd4a5U6YofAZeVP9DBvVgQ8ung4gVrOrQrXkU8QfVNAoXz5pfJo74GB7woIBFhZXsU6SKho7KnzT5inVCIOtWp7L5hyEnbySWQPHT2vAMCCAe2AY/Vv0N3HW14o8P3b4A6OU920wFB2kA7pkQNzO5OwH+HSttwG0PaIiQxYQIDAQA4'
    record4_out='"k=rsa; p=MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA4+VEVsoTbl6tYLJlhozqAGju3IgpSVdBAS5LMyzpHP8/L0/PlyVRJnm2xECjVk3DRqCmelyIvmraw1VtFz2aH6DRlDhHsZghj1DmGhwN+7NkwIb4hEvmytMVAz1WyiLH6Rm6Iemm/ZCt1RhrAMUYLxHA9mJgky76YCcf8/cX35xC+1vd4a5U6YofAZeVP9DBvVgQ8ung4g""VrOrQrXkU8QfVNAoXz5pfJo74GB7woIBFhZXsU6SKho7KnzT5inVCIOtWp7L5hyEnbySWQPHT2vAMCCAe2AY/Vv0N3HW14o8P3b4A6OU920wFB2kA7pkQNzO5OwH+HSttwG0PaIiQxYQIDAQA4"'

    # Test Create
    run v-add-dns-record $user $domain 'test-long-txt' 'TXT' "$record3_in" '' 50
    assert_success
    refute_output

    assert_file_contains "$HOMEDIR/$user/conf/dns/${domain}.db" "$record3_out"

    # Test Edit
    run v-change-dns-record $user $domain 50 'test-long-txt' 'TXT' "$record4_in"
    assert_success
    refute_output

    assert_file_contains "$HOMEDIR/$user/conf/dns/${domain}.db" "$record4_out"

    # Test Cleanup
    run v-delete-dns-record $user $domain 50
    assert_success
    refute_output
}

@test "DNS: Check serial rollover from max 32-bit value to 1 (RFC 1982)" {
	[ -z "$DNS_SYSTEM" ] && skip

	USER_DATA=$HESTIA/data/users/$user
	local zn_conf="$HOMEDIR/$user/conf/dns/${domain}.db"

	# Seed the zone's current serial to the max unsigned 32-bit value so the
	# next update has to wrap around per RFC 1982 (serial 0 is skipped, so it
	# wraps to 1, not 0).
	sed -i -E "0,/^[[:space:]]*[0-9]+[[:space:]]*\$/s//                                            4294967295/" "$zn_conf"
	assert_file_contains "$zn_conf" "4294967295"

	# Any DNS-mutating command runs update_domain_serial() as a side effect.
	run v-change-dns-domain-ttl $user $domain 3600
	assert_success
	refute_output

	run get_object_value 'dns' 'DOMAIN' "$domain" '$SERIAL'
	assert_success
	assert_output "0000000001"
}

@test "DNS: Change domain ip" {
    run v-change-dns-domain-ip $user $domain 127.0.0.1
    assert_success
    refute_output
}

@test "DNS: Suspend domain" {
    run v-suspend-dns-domain $user $domain
    assert_success
    refute_output
}

@test "DNS: Unsuspend domain" {
    run v-unsuspend-dns-domain $user $domain
    assert_success
    refute_output
}

@test "DNS: Rebuild suspended domain keeps its records" {
    [ -z "$DNS_SYSTEM" ] && skip

    run v-add-dns-domain $user "rebuild-$domain" 198.18.0.125
    assert_success
    refute_output
    local zone="$HOMEDIR/$user/conf/dns/rebuild-$domain.db"
    local before="$(dns_zone_file $user "rebuild-$domain")"
    local serial=$(grep -E '^ +[0-9]{10}$' "$zone")

    run v-suspend-dns-domain $user "rebuild-$domain"
    assert_success
    run v-rebuild-dns-domains $user
    assert_success
    run grep -F "/dns/rebuild-$domain.db" /etc/bind/named.conf
    assert_failure

    run v-unsuspend-dns-domain $user "rebuild-$domain"
    assert_success
    refute_output
    assert_file_contains /etc/bind/named.conf "/dns/rebuild-$domain.db"

    assert_equal "$(dns_zone_file $user "rebuild-$domain")" "$before"
    assert [ $(grep -E '^ +[0-9]{10}$' "$zone") -gt $serial ]
    if command -v named-checkzone > /dev/null; then
        run named-checkzone -i local "rebuild-$domain" "$zone"
        assert_success
    fi
}

@test "DNS: Rebuild domain only leaves out a suspended record" {
    [ -z "$DNS_SYSTEM" ] && skip

    local before="$(dns_zone_file $user "rebuild-$domain")"
    # The last record, its flag must not be taken for the one of the domain
    local id=$(tail -n1 "$HESTIA/data/users/$user/dns/rebuild-$domain.conf" | cut -d "'" -f 2)

    run v-suspend-dns-record $user "rebuild-$domain" "$id"
    assert_success
    run v-rebuild-dns-domain $user "rebuild-$domain"
    assert_success

    assert_file_contains /etc/bind/named.conf "/dns/rebuild-$domain.db"
    assert_equal "$(dns_zone_file $user "rebuild-$domain")" "$(echo "$before" | head -n -1)"
}

@test "DNS: Rebuild and unsuspend IDN domain without a UTF-8 locale" {
    [ -z "$DNS_SYSTEM" ] && skip

    run v-add-dns-domain $user bløst.рф 198.18.0.125
    assert_success
    local before="$(dns_zone_file $user bløst.рф)"

    run env LC_ALL=C v-rebuild-dns-domains $user
    assert_success
    assert_file_contains /etc/bind/named.conf 'zone "xn--blst-hra.xn--p1ai" '
    assert_equal "$(dns_zone_file $user bløst.рф)" "$before"

    run env LC_ALL=C v-suspend-dns-domain $user bløst.рф
    assert_success
    run grep -F "/dns/bløst.рф.db" /etc/bind/named.conf
    assert_failure

    run env LC_ALL=C v-unsuspend-dns-domain $user bløst.рф
    assert_success
    assert_file_contains /etc/bind/named.conf 'zone "xn--blst-hra.xn--p1ai" '
    assert_equal "$(dns_zone_file $user bløst.рф)" "$before"
    run grep -F 'zone ""' /etc/bind/named.conf
    assert_failure
}

@test "DNS: Delete rebuilt domains" {
    [ -z "$DNS_SYSTEM" ] && skip

    run v-delete-dns-domain $user "rebuild-$domain"
    assert_success
    refute_output

    run v-delete-dns-domain $user bløst.рф
    assert_success
    refute_output
}

@test "DNS: Rebuild" {
    run v-rebuild-dns-domains $user
    assert_success
    refute_output
}

#----------------------------------------------------------#
#                         MAIL                             #
#----------------------------------------------------------#

@test "MAIL: Add domain" {
    run v-add-mail-domain $user $domain
    assert_success
    refute_output

    validate_mail_domain $user $domain
}

@test "MAIL: Add mail domain webmail client (Roundcube)" {
    run v-add-mail-domain-webmail $user $domain "roundcube" "yes"
    assert_success
    refute_output

    # echo -e "<?php\necho 'Server: ' . \$_SERVER['SERVER_SOFTWARE'];" > /var/lib/roundcube/check_server.php
    validate_webmail_domain $user $domain 'Welcome to Roundcube Webmail'
    # rm /var/lib/roundcube/check_server.php
}

@test "Mail: Add SSL to mail domain" {
    # Use generated certificates during WEB Generate Self signed certificate
    run v-add-mail-domain-ssl $user $domain /tmp
    assert_success
    refute_output

    validate_webmail_domain $user $domain 'Welcome to Roundcube Webmail'
}

@test "MAIL: Enable webmail HTTP/3" {
    if ! nginx -V 2>&1 | grep -q http_v3_module; then
        skip "nginx without http_v3_module"
    fi

    run v-add-mail-domain-ssl-http3 $user $domain
    assert_success
    refute_output

    http3conf="$HOMEDIR/$user/conf/mail/$domain/nginx.ssl.conf_http3"
    assert_file_exist "$http3conf"
    assert_file_contains "$http3conf" ":443 quic;"
    assert_file_contains "$http3conf" "add_header Alt-Svc 'h3=\":443\"; ma=86400' always;"

    run nginx -t
    assert_success

    run v-list-mail-domain $user $domain json
    assert_output --partial '"SSL_HTTP3": "yes"'

    # Last column of the plain list
    run bash -c "v-list-mail-domains $user plain | awk -F'\t' -v d='$domain' '\$1 == d {print \$NF}'"
    assert_output "yes"
}

@test "MAIL: Webmail HTTP/3 survives a webmail client change and a rebuild" {
    if ! nginx -V 2>&1 | grep -q http_v3_module; then
        skip "nginx without http_v3_module"
    fi
    http3conf="$HOMEDIR/$user/conf/mail/$domain/nginx.ssl.conf_http3"

    # Disabling webmail removes the listener but keeps the setting
    run v-delete-mail-domain-webmail $user $domain yes
    assert_success
    assert_file_not_exist "$http3conf"
    run v-list-mail-domain $user $domain json
    assert_output --partial '"SSL_HTTP3": "yes"'

    run v-add-mail-domain-webmail $user $domain "roundcube" "yes"
    assert_success
    assert_file_contains "$http3conf" ":443 quic;"

    # A rebuild also opens UDP 443 again if the rule was deleted
    if [ -n "$FIREWALL_SYSTEM" ]; then
        delete_http3_firewall_rules
    fi
    run v-rebuild-mail-domain $user $domain
    assert_success
    assert_file_contains "$http3conf" ":443 quic;"
    if [ -n "$FIREWALL_SYSTEM" ]; then
        assert_file_contains "$HESTIA/data/firewall/rules.conf" "PROTOCOL='UDP' PORT='443'"
    fi

    run nginx -t
    assert_success
}

@test "MAIL: Disable webmail HTTP/3" {
    if ! nginx -V 2>&1 | grep -q http_v3_module; then
        skip "nginx without http_v3_module"
    fi

    run v-delete-mail-domain-ssl-http3 $user $domain
    assert_success
    refute_output
    assert_file_not_exist "$HOMEDIR/$user/conf/mail/$domain/nginx.ssl.conf_http3"

    run v-list-mail-domain $user $domain json
    assert_output --partial '"SSL_HTTP3": "no"'

    # Remove the UDP rule so the firewall tests see the default rule numbers
    if [ -n "$FIREWALL_SYSTEM" ]; then
        delete_http3_firewall_rules
    fi
}

@test "WEB: Delete Let's Encrypt resets the flag when SSL is already disabled" {
    run v-add-web-domain $user "le-$rootdomain"
    assert_success
    refute_output

    sed -i "/^DOMAIN='le-$rootdomain'/ s/LETSENCRYPT='no'/LETSENCRYPT='yes'/" $HESTIA/data/users/$user/web.conf
    run grep "^DOMAIN='le-$rootdomain'" $HESTIA/data/users/$user/web.conf
    assert_output --partial " SSL='no'"
    assert_output --partial " LETSENCRYPT='yes'"

    run v-delete-letsencrypt-domain $user "le-$rootdomain" no
    assert_success
    refute_output

    run grep "^DOMAIN='le-$rootdomain'" $HESTIA/data/users/$user/web.conf
    assert_output --partial " LETSENCRYPT='no'"

    run v-delete-web-domain $user "le-$rootdomain"
    assert_success
    refute_output
}

@test "MAIL: Delete Let's Encrypt resets the flag when SSL is already disabled" {
    run v-add-mail-domain $user "le-$rootdomain"
    assert_success
    refute_output

    sed -i "/^DOMAIN='le-$rootdomain'/ s/LETSENCRYPT='no'/LETSENCRYPT='yes'/" $HESTIA/data/users/$user/mail.conf
    run grep "^DOMAIN='le-$rootdomain'" $HESTIA/data/users/$user/mail.conf
    assert_output --partial " SSL='no'"
    assert_output --partial " LETSENCRYPT='yes'"

    run v-delete-letsencrypt-domain $user "le-$rootdomain" no yes
    assert_success
    refute_output

    run grep "^DOMAIN='le-$rootdomain'" $HESTIA/data/users/$user/mail.conf
    assert_output --partial " LETSENCRYPT='no'"

    run v-delete-mail-domain $user "le-$rootdomain"
    assert_success
    refute_output
}

@test "Mail: Recount U_MAIL_SSL" {
    # A wrong counter must be set back to the number of mail domains with SSL
    sed -i "s/^U_MAIL_SSL=.*/U_MAIL_SSL='99'/" $HESTIA/data/users/$user/user.conf
    ssl_domains=$(grep -c " SSL='yes'" $HESTIA/data/users/$user/mail.conf)
    run v-update-user-counters $user
    assert_success
    refute_output
    run grep "^U_MAIL_SSL=" $HESTIA/data/users/$user/user.conf
    assert_output "U_MAIL_SSL='$ssl_domains'"
}

@test "MAIL: Add mail domain webmail client (SnappyMail)" {
    if [ -z "$(echo $WEBMAIL_SYSTEM | grep -w "snappymail")" ]; then
        skip "Webmail client SnappyMail not installed"
    fi
    run v-add-mail-domain-webmail $user $domain "snappymail" "yes"
    assert_success
    refute_output
    validate_mail_domain $user $domain

    validate_webmail_domain $user $domain 'SnappyMail Webmail'
}

@test "MAIL: Disable webmail client" {
    run v-add-mail-domain-webmail $user $domain "disabled" "yes"
    assert_success
    refute_output
    validate_mail_domain $user $domain

    validate_webmail_domain $user $domain 'Success!'

    run v-add-mail-domain-webmail $user $domain "roundcube" "yes"
    assert_success
    refute_output
}

@test "MAIL: Add domain (duplicate)" {
    run v-add-mail-domain $user $domain
    assert_failure $E_EXISTS
}

@test "MAIL: Add account" {
    run v-add-mail-account $user $domain test "$userpass2"
    assert_success
    assert_file_contains /etc/exim4/domains/$domain/limits "test@$domain"
    refute_output
}

@test "MAIL: Account password hash is bcrypt with cost 10" {
	run grep "ACCOUNT='test'" "$HESTIA/data/users/$user/mail/$domain.conf"
	assert_output --partial "MD5='{BLF-CRYPT}\$2y\$10\$"
	run v-generate-password-hash bcrypt 16 "$userpass2"
	assert_failure
	run v-generate-password-hash bcrypt 10 "$(printf 'a%.0s' {1..73})"
	assert_failure
}

@test "MAIL: Add account (duplicate)" {
	run v-add-mail-account $user $domain test "$userpass2"
	assert_failure $E_EXISTS
}

@test "MAIL: No weak password hash without bcrypt and Argon2id" {
	local stub hash
	stub=$(mktemp -d)
	printf '#!/bin/sh\necho "MD5 MD5-CRYPT SHA512-CRYPT"\n' > "$stub/doveadm"
	chmod +x "$stub/doveadm"
	hash=$(grep "ACCOUNT='test'" "$HESTIA/data/users/$user/mail/$domain.conf")

	PATH="$stub:$PATH" run v-add-mail-account $user $domain nohash "$userpass2"
	assert_failure $E_NOTEXIST
	assert_output --partial "password hash"
	run grep "ACCOUNT='nohash'" "$HESTIA/data/users/$user/mail/$domain.conf"
	assert_failure
	assert_dir_not_exist "/home/$user/mail/$domain/nohash"

	PATH="$stub:$PATH" run v-change-mail-account-password $user $domain test "$userpass1"
	assert_failure $E_NOTEXIST
	run grep "ACCOUNT='test'" "$HESTIA/data/users/$user/mail/$domain.conf"
	assert_output "$hash"
	rm -rf "$stub"
}

@test "MAIL: Add account 2" {
	run v-add-mail-account $user $domain random "$userpass2"
	assert_success
	assert_file_contains  /etc/exim4/domains/$domain/limits "random@$domain"
	refute_output
}

@test "MAIL: Add account alias" {
	run v-add-mail-account-alias $user $domain test hestiacprocks
	assert_success
	assert_file_contains /etc/exim4/domains/$domain/aliases "hestiacprocks@$domain"
	refute_output
}

@test "MAIL: Add account alias 2" {
	run v-add-mail-account-alias $user $domain test hestiacprocks2
	assert_success
	assert_file_contains /etc/exim4/domains/$domain/aliases "hestiacprocks2@$domain"
	refute_output
}

@test "MAIL: Add account alias 3" {
	run v-add-mail-account-alias $user $domain test hestiacp
	assert_success
	assert_file_contains /etc/exim4/domains/$domain/aliases "hestiacp@$domain"
	refute_output
}

@test "MAIL: Add account 3" {
	run v-add-mail-account $user $domain hestia "$userpass2"
	assert_success
	assert_file_contains /etc/exim4/domains/$domain/limits "hestia@$domain"
	refute_output
}

@test "MAIL: Add account 4" {
	run v-add-mail-account $user $domain hestiarocks3 "$userpass2"
	assert_success
	assert_file_contains /etc/exim4/domains/$domain/limits "hestiarocks3@$domain"
	refute_output
}

@test "MAIL: Add account 5" {
		run v-add-mail-account $user $domain 01 "$userpass2"
		assert_success
		assert_file_contains /etc/exim4/domains/$domain/limits "01@$domain"
		refute_output
}

@test "MAIL: Add account 6" {
		run v-add-mail-account $user $domain "0aa" "$userpass2"
		assert_success
		assert_file_contains /etc/exim4/domains/$domain/limits "0aa@$domain"
		refute_output
}

@test "MAIL: Add account alias Invalid length" {
	run v-add-mail-account-alias $user $domain test 'hestiacp-really-rocks-but-i-want-to-have-feature-xyz-and-i-want-it-now'
	assert_failure $E_INVALID
}
@test "MAIL: Add account alias Invalid" {
	run v-add-mail-account-alias $user $domain test 'test+123'
	assert_failure $E_INVALID
}
@test "MAIL: Add account alias starting with -" {
	run v-add-mail-account-alias $user $domain test '-test'
	assert_success
}
@test "MAIL: Add account alias ending with -" {
	run v-add-mail-account-alias $user $domain test 'test-'
	assert_success
}
@test "MAIL: Add account alias Invalid 2" {
	run v-add-mail-account-alias $user $domain test 'hestia@test'
	assert_failure $E_INVALID
}

@test "MAIL: Add account alias (duplicate)" {
	run v-add-mail-account-alias $user $domain test hestiacprocks
	assert_failure $E_EXISTS
}

@test "MAIL: change mail account password" {
  run curl -k -X POST -d "email=test@$domain&password=$userpass2&new=123456" https://localhost:8083/reset/mail/
  assert_success
  assert_output --partial "==ok=="
}

@test "MAIL: change mail account password (Incorrect PW)" {
  run curl -k -X POST -d "email=test@$domain&password=$userpass2&new=123456" https://localhost:8083/reset/mail/
  assert_success
  assert_output --partial "error"
}

@test "MAIL: Change rate limit" {
    run v-change-mail-account-rate-limit $user $domain test 10
    assert_file_contains /etc/exim4/domains/$domain/limits "test@$domain:10"
}

@test "MAIL: Only root can write to the mail domain configuration directory" {
    # The web server includes files from this directory as root, and dovecot
    # runs the mail processes of every user with group mail
    run stat -c '%U:%G %a' $HOMEDIR/$user/conf/mail/$domain
    assert_success
    assert_output 'root:mail 751'

    run find $HOMEDIR/$user/conf/mail/$domain -maxdepth 1 -type f -perm /022
    assert_success
    refute_output

    # exim and dovecot still have to read it
    run stat -c '%G %a' $HOMEDIR/$user/conf/mail/$domain/passwd
    assert_success
    assert_output 'mail 640'

    # A rebuild must not open it again
    run v-rebuild-mail-domain $user $domain
    assert_success
    refute_output

    run stat -c '%U:%G %a' $HOMEDIR/$user/conf/mail/$domain
    assert_success
    assert_output 'root:mail 751'

    run find $HOMEDIR/$user/conf/mail/$domain -maxdepth 1 -type f -perm /022
    assert_success
    refute_output

    # The web server configuration in it belongs to root
    run find $HOMEDIR/$user/conf/mail/$domain -maxdepth 1 -type f -name '*.conf*' ! -user root
    assert_success
    refute_output
}

@test "MAIL: Delete account" {
    run v-delete-mail-account $user $domain test
    assert_success
    refute_output
}

@test "MAIL: Delete missing account" {
    run v-delete-mail-account $user $domain test
    assert_failure $E_NOTEXIST
}

@test "MAIL: Delete account deletes its autoreply message" {
	local exim_msg="$HOMEDIR/$user/conf/mail/$domain/autoreply.away.msg"
	local panel_msg="$HESTIA/data/users/$user/mail/away@$domain.msg"
	local senders="/var/spool/exim4/autoreply.away@$domain"

	run v-add-mail-account $user $domain away "$userpass2"
	assert_success
	run v-add-mail-account-autoreply $user $domain away 'Back on Monday'
	assert_success
	assert_file_exist "$exim_msg"
	assert_file_exist "$panel_msg"

	run v-delete-mail-account-autoreply $user $domain away
	assert_success
	assert_file_not_exist "$exim_msg"
	assert_file_not_exist "$panel_msg"

	run v-add-mail-account-autoreply $user $domain away 'Back on Monday'
	assert_success
	# Written by exim: the addresses that already got the autoreply
	touch "$senders"
	run v-delete-mail-account $user $domain away
	assert_success
	assert_file_not_exist "$exim_msg"
	assert_file_not_exist "$panel_msg"
	assert_file_not_exist "$senders"
}

@test "MAIL: Rebuild mail domain" {
    run v-rebuild-mail-domains $user
    assert_success
    refute_output
}

@test "MAIL: Add domain with accounts to suspend and rebuild" {
    run v-add-mail-domain $user "rebuild-$domain"
    assert_success
    refute_output

    for account in first second; do
        run v-add-mail-account $user "rebuild-$domain" $account "$userpass2"
        assert_success
        run v-add-mail-account-alias $user "rebuild-$domain" $account "$account-alias"
        assert_success
        run v-add-mail-account-forward $user "rebuild-$domain" $account "$account@example.com"
        assert_success
    done
    run v-add-mail-account-fwd-only $user "rebuild-$domain" second
    assert_success
    run v-change-mail-account-rate-limit $user "rebuild-$domain" second 10
    assert_success
    run v-add-mail-domain-catchall $user "rebuild-$domain" "first@rebuild-$domain"
    assert_success
}

@test "MAIL: Rebuild suspended mail domain keeps its accounts" {
    local before="$(mail_domain_account_files $user "rebuild-$domain")"
    assert_file_contains "$HOMEDIR/$user/conf/mail/rebuild-$domain/passwd" "^second:{"

    run v-suspend-mail-domain $user "rebuild-$domain"
    assert_success
    validate_mail_domain_offline "rebuild-$domain"

    run v-rebuild-mail-domains $user
    assert_success
    validate_mail_domain_offline "rebuild-$domain"
    assert_equal "$(mail_domain_account_files $user "rebuild-$domain")" "$before"

    run v-unsuspend-mail-domain $user "rebuild-$domain"
    assert_success
    assert_link_exist "/etc/exim4/domains/rebuild-$domain"
    assert_equal "$(mail_domain_account_files $user "rebuild-$domain")" "$before"
}

@test "MAIL: Rebuild mail domain keeps a suspended account" {
    local before="$(mail_domain_account_files $user "rebuild-$domain")"

    run v-suspend-mail-account $user "rebuild-$domain" second
    assert_success

    run v-rebuild-mail-domain $user "rebuild-$domain"
    assert_success
    refute_output

    assert_file_contains "$HOMEDIR/$user/conf/mail/rebuild-$domain/passwd" "^second:SUSPENDED:"
    assert_file_contains "$HOMEDIR/$user/conf/mail/rebuild-$domain/passwd" "^first:{"
    # Only the password differs
    assert_equal "$(mail_domain_account_files $user "rebuild-$domain" | grep -v '^second:SUSPENDED:')" \
        "$(echo "$before" | grep -v '^second:{')"
    run get_object_value 'mail' 'DOMAIN' "rebuild-$domain" '$ACCOUNTS'
    assert_output '2'

    run v-unsuspend-mail-account $user "rebuild-$domain" second
    assert_success
    assert_equal "$(mail_domain_account_files $user "rebuild-$domain")" "$before"
}

@test "MAIL: Delete domain with rebuilt accounts" {
    run v-delete-mail-domain $user "rebuild-$domain"
    assert_success
    refute_output
}

@test "MAIL: Delete DKIM" {
    run v-delete-mail-domain-dkim $user $domain
    assert_success
    refute_output

    run grep "RECORD='mail._domainkey'" "${HESTIA}/data/users/${user}/dns/${domain}.conf"
    assert_failure
    refute_output
}

@test "MAIL: Add DKIM" {
    run v-add-mail-domain-dkim $user $domain
    assert_success
    refute_output

    run grep "RECORD='mail._domainkey'" "${HESTIA}/data/users/${user}/dns/${domain}.conf"
    assert_success
    assert_output  --partial "RECORD='mail._domainkey' TYPE='TXT'"
}

@test "MAIL: Add DKIM with custom selector" {
    run v-delete-mail-domain-dkim $user $domain
    assert_success
    refute_output

    run v-add-mail-domain-dkim $user $domain '' hestia
    assert_success
    refute_output

    run grep "RECORD='hestia._domainkey'" "${HESTIA}/data/users/${user}/dns/${domain}.conf"
    assert_success
    assert_output --partial "RECORD='hestia._domainkey' TYPE='TXT'"

    run grep "RECORD='mail._domainkey'" "${HESTIA}/data/users/${user}/dns/${domain}.conf"
    assert_failure
    refute_output
}

@test "MAIL: Delete DKIM but preserve custom dkim records" {
    run v-add-dns-record $user $domain 'k2._domainkey' 'TXT' 'v=DKIM1; k=rsa; p=123456'
    assert_success
    refute_output

    run v-delete-mail-domain-dkim $user $domain
    assert_success
    refute_output

    run grep "RECORD='k2._domainkey'" "${HESTIA}/data/users/${user}/dns/${domain}.conf"
    assert_success
    assert_output --partial "RECORD='k2._domainkey' TYPE='TXT'"
}

@test "MAIL: Add IDN domain bløst.рф" {
    run v-add-mail-domain $user bløst.рф
    assert_success
    refute_output

    assert_dir_exist $HOMEDIR/$user/mail/xn--blst-hra.xn--p1ai
}

@test "MAIL: Add account on IDN domain uses punycode mailbox path" {
    run v-add-mail-account $user bløst.рф test "$userpass2"
    assert_success
    refute_output

    validate_mail_account_path $user bløst.рф xn--blst-hra.xn--p1ai test
}

@test "MAIL: Change account password on IDN domain keeps punycode mailbox path" {
    run v-change-mail-account-password $user bløst.рф test "$userpass1"
    assert_success
    refute_output

    validate_mail_account_path $user bløst.рф xn--blst-hra.xn--p1ai test
}

@test "MAIL: Change account quota on IDN domain keeps punycode mailbox path" {
    run v-change-mail-account-quota $user bløst.рф test 200
    assert_success
    refute_output

    validate_mail_account_path $user bløst.рф xn--blst-hra.xn--p1ai test
    assert_file_contains $HOMEDIR/$user/conf/mail/bløst.рф/passwd ":200:"
}

@test "MAIL: Suspend and unsuspend account on IDN domain keeps punycode mailbox path" {
    run v-suspend-mail-account $user bløst.рф test
    assert_success
    refute_output

    run v-unsuspend-mail-account $user bløst.рф test
    assert_success
    refute_output

    validate_mail_account_path $user bløst.рф xn--blst-hra.xn--p1ai test
}

@test "MAIL: SMTP relay of IDN domain" {
    run v-add-mail-domain-smtp-relay $user bløst.рф relay.example.com relayuser "$userpass2" 587
    assert_success
    refute_output
    assert_file_contains /etc/exim4/domains/xn--blst-hra.xn--p1ai/smtp_relay.conf "^host:relay.example.com$"

    run v-delete-mail-domain-smtp-relay $user bløst.рф
    assert_success
    refute_output
    assert_file_not_exist /etc/exim4/domains/xn--blst-hra.xn--p1ai/smtp_relay.conf
}

@test "MAIL: Rebuild IDN domain keeps punycode mailbox path" {
    run v-rebuild-mail-domain $user bløst.рф
    assert_success
    refute_output

    validate_mail_account_path $user bløst.рф xn--blst-hra.xn--p1ai test
}

@test "MAIL: Suspend and unsuspend IDN domain" {
    assert_equal "$(mail_domain_links $user bløst.рф)" "xn--blst-hra.xn--p1ai"

    run v-suspend-mail-domain $user bløst.рф
    assert_success
    assert_equal "$(mail_domain_links $user bløst.рф)" ""

    run v-unsuspend-mail-domain $user bløst.рф
    assert_success
    assert_equal "$(mail_domain_links $user bløst.рф)" "xn--blst-hra.xn--p1ai"
    # A link to a folder that already exists would be followed
    run find "$HOMEDIR/$user/conf/mail/bløst.рф" -type l
    refute_output
}

@test "MAIL: Rebuild suspended IDN domain" {
    run v-suspend-mail-domain $user bløst.рф
    assert_success
    run v-rebuild-mail-domain $user bløst.рф
    assert_success
    assert_equal "$(mail_domain_links $user bløst.рф)" ""

    run v-unsuspend-mail-domain $user bløst.рф
    assert_success
    assert_equal "$(mail_domain_links $user bløst.рф)" "xn--blst-hra.xn--p1ai"
}

@test "MAIL: Suspend, unsuspend and rebuild IDN domain without a UTF-8 locale" {
    run env LC_ALL=C v-suspend-mail-domain $user bløst.рф
    assert_success
    assert_equal "$(mail_domain_links $user bløst.рф)" ""

    run env LC_ALL=C v-unsuspend-mail-domain $user bløst.рф
    assert_success
    assert_equal "$(mail_domain_links $user bløst.рф)" "xn--blst-hra.xn--p1ai"

    run env LC_ALL=C v-rebuild-mail-domain $user bløst.рф
    assert_success
    assert_equal "$(mail_domain_links $user bløst.рф)" "xn--blst-hra.xn--p1ai"
}

@test "MAIL: Suspend and unsuspend IDN domain removes a link with the UTF-8 name" {
    ln -sfn "$HOMEDIR/$user/conf/mail/bløst.рф" /etc/exim4/domains/bløst.рф
    run v-suspend-mail-domain $user bløst.рф
    assert_success
    assert_equal "$(mail_domain_links $user bløst.рф)" ""

    ln -sfn "$HOMEDIR/$user/conf/mail/bløst.рф" /etc/exim4/domains/bløst.рф
    run v-unsuspend-mail-domain $user bløst.рф
    assert_success
    assert_equal "$(mail_domain_links $user bløst.рф)" "xn--blst-hra.xn--p1ai"
}

@test "MAIL: Delete IDN domain bløst.рф" {
    # Left behind by older versions
    ln -sfn "$HOMEDIR/$user/conf/mail/bløst.рф" /etc/exim4/domains/bløst.рф

    run v-delete-mail-domain $user bløst.рф
    assert_success
    refute_output
    assert_equal "$(mail_domain_links $user bløst.рф)" ""
}

@test "MAIL: Delete domain removes its webmail logs" {
    if [ "$WEB_SYSTEM" != "nginx" ] && [ "$PROXY_SYSTEM" != "nginx" ]; then
        skip "Webmail logs are written by nginx"
    fi
    if [ -z "$WEBMAIL_ALIAS" ]; then
        skip "No webmail alias"
    fi

    run v-add-mail-domain $user "logs-$domain"
    assert_success
    refute_output

    # The logs nginx writes and the copies logrotate keeps
    log="/var/log/nginx/domains/$WEBMAIL_ALIAS.logs-$domain"
    assert_file_contains "$HOMEDIR/$user/conf/mail/logs-$domain/nginx.conf" "$log.log"
    touch "$log.log" "$log.error.log" "$log.log.1" "$log.log.2.gz" "$log.error.log.1"
    # A log of another domain whose name starts the same way
    other="/var/log/nginx/domains/$WEBMAIL_ALIAS.logs-$domain.uk.log"
    touch "$other"

    run v-delete-mail-domain $user "logs-$domain"
    assert_success
    refute_output

    assert_file_not_exist "$log.log"
    assert_file_not_exist "$log.error.log"
    assert_file_not_exist "$log.log.1"
    assert_file_not_exist "$log.log.2.gz"
    assert_file_not_exist "$log.error.log.1"
    assert_file_exist "$other"
    rm -f "$other"
}


#----------------------------------------------------------#
#    Limit possibilities adding different owner domain     #
#----------------------------------------------------------#

@test "Allow Users: User can't add user.user2.com " {
    # Case: admin company.tld
    # users should not be allowed to add user.company.tld
    run v-add-user $user2 $user2 $user@hestiacp.com default "Super Test"
    assert_success
    refute_output

    run v-add-web-domain $user2 $rootdomain
    assert_success
    refute_output

    run v-add-web-domain $user $subdomain
    assert_failure $E_EXISTS
}

@test "Allow Users: User can't add user.user2.com as alias" {
    run v-add-web-domain-alias $user $domain $subdomain
    assert_failure $E_EXISTS
}

@test "Allow Users: User can't add user.user2.com as mail domain" {
    run v-add-mail-domain $user $subdomain
    assert_failure $E_EXISTS
}

@test "Allow Users: User can't add user.user2.com as dns domain" {
    run v-add-dns-domain $user $subdomain 198.18.0.125
    assert_failure $E_EXISTS
}

@test "Allow Users: Set Allow users" {
    # Allow user to yes allows
    # Case: admin company.tld
    # users are allowed to add user.company.tld
    run v-add-web-domain-allow-users $user2 $rootdomain
    assert_success
    refute_output
}

@test "Allow Users: User can add user.user2.com" {
    run v-add-web-domain $user $subdomain
    assert_success
    refute_output
}

@test "Allow Users: User can add user.user2.com as alias" {
    run v-delete-web-domain $user $subdomain
    assert_success
    refute_output

    run v-add-web-domain-alias $user $domain $subdomain
    assert_success
    refute_output
}

@test "Allow Users: User can add user.user2.com as mail domain" {
    run v-add-mail-domain $user $subdomain
    assert_success
    refute_output
}

@test "Allow Users: User can add user.user2.com as dns domain" {
    run v-add-dns-domain $user $subdomain 198.18.0.125
    assert_success
    refute_output
}

@test "Allow Users: Cleanup tests" {
    run v-delete-dns-domain $user $subdomain
    assert_success
    refute_output

    run v-delete-mail-domain $user $subdomain
    assert_success
    refute_output
}


@test "Allow Users: Set Allow users no" {
    run v-delete-web-domain-alias $user $domain $subdomain
    assert_success
    refute_output

    run v-delete-web-domain-allow-users $user2 $rootdomain
    assert_success
    refute_output
}

@test "Allow Users: User can't add user.user2.com again" {
    run v-add-web-domain $user $subdomain
    assert_failure $E_EXISTS
}

@test "Allow Users: user2 can add user.user2.com again" {
    run v-add-web-domain $user2 $subdomain
    assert_success
    refute_output
}

#----------------------------------------------------------#
#                         DB                               #
#----------------------------------------------------------#

@test "MYSQL: Add database" {
    run v-add-database $user database dbuser 1234 mysql
    assert_success
    refute_output
    # validate_database mysql database_name database_user password
    validate_database mysql $database $dbuser 1234
}

@test "MYSQL: Add Database (Duplicate)" {
    run v-add-database $user database dbuser 1234 mysql
    assert_failure $E_EXISTS
}

@test "MYSQL: Rebuild Database" {
    run v-rebuild-database $user $database
    assert_success
    refute_output
}

@test "MYSQL: Change database user password" {
    run v-change-database-password $user $database 123456
    assert_success
    refute_output

    validate_database mysql $database $dbuser 123456
}

@test "MYSQL: Change database user" {
    run v-change-database-user $user $database database
    assert_success
    refute_output
    validate_database mysql $database $database 123456
}

@test "MYSQL: Suspend database" {
    run v-suspend-database $user $database
    assert_success
    refute_output
}

@test "MYSQL: Unsuspend database" {
    run v-unsuspend-database $user $database
    assert_success
    refute_output
}

@test "MYSQL: Delete database" {
    run v-delete-database $user $database
    assert_success
    refute_output
}

@test "MYSQL: Delete missing database" {
    run v-delete-database $user $database
    assert_failure $E_NOTEXIST
}

#----------------------------------------------------------#
#     DB grants: "_" must not act as a wildcard            #
#----------------------------------------------------------#
# A GRANT on `test-5285_wc_db`.* with an unescaped name also covers
# `test-5285_wcxdb`, which stands in for a database of another customer
# (GHSA-g95g-h6p5-m6c6). The "foreign" database is created as root, outside
# Hestia, and the Hestia database user must never be able to use it.

# Run a query as the MySQL admin user Hestia uses for localhost
function mysql_root_query() {
    (
        source $HESTIA/func/db.sh
        mysql_connect localhost
        mysql_query_raw "$1"
    )
}

# Succeeds when <dbuser> with <password> can USE <database>
function mysql_user_can_use() {
    local dbuser=$1 password=$2 db=$3 cnf cli=mysql rc
    [ -x /usr/bin/mariadb ] && cli=mariadb
    cnf=$(mktemp /tmp/mysql.XXXXXX)
    chmod 600 "$cnf"
    printf "[client]\nhost='localhost'\nuser='%s'\npassword='%s'\n" "$dbuser" "$password" > "$cnf"
    echo "USE \`$db\`;" | $cli --defaults-file="$cnf" > /dev/null 2>&1
    rc=$?
    rm -f "$cnf"
    return $rc
}

# Recreate the grants older Hestia versions made (unescaped database name)
function mysql_add_legacy_grant() {
    mysql_root_query "GRANT ALL ON \`$1\`.* TO \`$2\`@\`%\`"
    mysql_root_query "GRANT ALL ON \`$1\`.* TO \`$2\`@localhost"
}

@test "MYSQL grants: Add database does not grant wildcard access" {
    mysql_root_query "CREATE DATABASE IF NOT EXISTS \`${user}_wcxdb\`"

    run v-add-database $user wc_db wcuser 1234abcd mysql
    assert_success
    refute_output

    run mysql_user_can_use "${user}_wcuser" 1234abcd "${user}_wc_db"
    assert_success
    run mysql_user_can_use "${user}_wcuser" 1234abcd "${user}_wcxdb"
    assert_failure

    run mysql_root_query "SHOW GRANTS FOR \`${user}_wcuser\`@localhost"
    assert_output --partial "${user}\\_wc\\_db"
}

@test "MYSQL grants: Rebuild database does not grant wildcard access" {
    run v-rebuild-database $user "${user}_wc_db"
    assert_success

    run mysql_user_can_use "${user}_wcuser" 1234abcd "${user}_wc_db"
    assert_success
    run mysql_user_can_use "${user}_wcuser" 1234abcd "${user}_wcxdb"
    assert_failure
}

@test "MYSQL grants: Change password does not grant wildcard access" {
    run v-change-database-password $user "${user}_wc_db" 5678abcd
    assert_success

    run mysql_user_can_use "${user}_wcuser" 5678abcd "${user}_wc_db"
    assert_success
    run mysql_user_can_use "${user}_wcuser" 5678abcd "${user}_wcxdb"
    assert_failure
}

@test "MYSQL grants: Legacy wildcard grant does reach the foreign database" {
    # Sanity check that the setup reproduces the issue, so the other
    # tests failing to reach the foreign database means something
    mysql_add_legacy_grant "${user}_wc_db" "${user}_wcuser"

    run mysql_user_can_use "${user}_wcuser" 5678abcd "${user}_wcxdb"
    assert_success
}

@test "MYSQL grants: Suspend removes legacy wildcard grant" {
    run v-suspend-database $user "${user}_wc_db"
    assert_success

    run mysql_user_can_use "${user}_wcuser" 5678abcd "${user}_wc_db"
    assert_failure
    run mysql_user_can_use "${user}_wcuser" 5678abcd "${user}_wcxdb"
    assert_failure
}

@test "MYSQL grants: Unsuspend does not grant wildcard access" {
    mysql_add_legacy_grant "${user}_wc_db" "${user}_wcuser"

    run v-unsuspend-database $user "${user}_wc_db"
    assert_success

    run mysql_user_can_use "${user}_wcuser" 5678abcd "${user}_wc_db"
    assert_success
    run mysql_user_can_use "${user}_wcuser" 5678abcd "${user}_wcxdb"
    assert_failure
}

@test "MYSQL grants: Upgrade migration replaces legacy wildcard grant" {
    mysql_add_legacy_grant "${user}_wc_db" "${user}_wcuser"
    run mysql_user_can_use "${user}_wcuser" 5678abcd "${user}_wcxdb"
    assert_success

    run bash -c 'source /etc/hestiacp/hestia.conf; source $HESTIA/func/main.sh; source $HESTIA/func/db.sh; mysql_migrate_legacy_db_grants'
    assert_success

    run mysql_user_can_use "${user}_wcuser" 5678abcd "${user}_wc_db"
    assert_success
    run mysql_user_can_use "${user}_wcuser" 5678abcd "${user}_wcxdb"
    assert_failure
}

@test "MYSQL grants: Temp user does not get wildcard access" {
    # TTL 0: no "at" job, the user is removed at the end of this test
    run v-add-database-temp-user $user "${user}_wc_db" mysql localhost 0
    assert_success
    local tmpuser tmppass
    tmpuser=$(echo "$output" | grep -o '"user": *"[^"]*"' | cut -d'"' -f4)
    tmppass=$(echo "$output" | grep -o '"password": *"[^"]*"' | cut -d'"' -f4)
    refute [ -z "$tmpuser" ]
    refute [ -z "$tmppass" ]

    run mysql_user_can_use "$tmpuser" "$tmppass" "${user}_wc_db"
    assert_success
    run mysql_user_can_use "$tmpuser" "$tmppass" "${user}_wcxdb"
    assert_failure

    run v-delete-database-temp-user $user "${user}_wc_db" "$tmpuser" mysql localhost
    assert_success
}

@test "SSO temp user: rejects a host with shell metacharacters" {
    # The host reaches a root-run "at" line; a value with shell metacharacters
    # must be refused outright, never scheduled (GHSA SSO chain).
    local payload="localhost';touch /tmp/hestia_sso_rce_\$\$;#"
    rm -f /tmp/hestia_sso_rce_*
    run v-add-database-temp-user $user "${user}_wc_db" mysql "$payload" 1
    assert_failure
    assert_output --partial "invalid host format"
    # Nothing must have been scheduled with the payload
    run bash -c "at -l >/dev/null 2>&1 && for j in \$(atq 2>/dev/null | awk '{print \$1}'); do at -c \"\$j\" 2>/dev/null; done | grep -c 'touch /tmp/hestia_sso_rce'"
    assert_output "0"
    assert_file_not_exist "/tmp/hestia_sso_rce_"
}

@test "SSO temp user: accepts a valid configured host" {
    run v-add-database-temp-user $user "${user}_wc_db" mysql localhost 0
    assert_success
    local tmpuser
    tmpuser=$(echo "$output" | grep -o '"user": *"[^"]*"' | cut -d'"' -f4)
    refute [ -z "$tmpuser" ]
    run v-delete-database-temp-user $user "${user}_wc_db" "$tmpuser" mysql localhost
    assert_success
}

@test "SSO token: signed with keyed HMAC, not truncatable bcrypt" {
    # The SSO token must be a keyed HMAC compared in constant time. bcrypt
    # (password_hash/password_verify) ignores input past 72 bytes, which let
    # the key be pushed out and the token forged offline.
    local sso="$HESTIA/install/deb/phpmyadmin/hestia-sso.php"
    local gen="$HESTIA/web/templates/pages/list_db.php"
    assert_file_exist "$sso"
    assert_file_exist "$gen"

    # Verifier: HMAC + constant-time compare, and no bcrypt verify
    run grep -q "hash_hmac" "$sso"; assert_success
    run grep -q "hash_equals" "$sso"; assert_success
    run grep -q "password_verify" "$sso"; assert_failure
    # exp is bounded to a short digit string
    run grep -q "ctype_digit" "$sso"; assert_success

    # Generator: the SSO token line uses hash_hmac, not password_hash
    run grep -q "hestia_sso_token = hash_hmac" "$gen"; assert_success
    run bash -c "grep -A3 'hestia_sso_token =' '$gen' | grep -q 'password_hash'"; assert_failure
}

@test "MYSQL grants: Delete database removes all grants" {
    mysql_add_legacy_grant "${user}_wc_db" "${user}_wcuser"

    run v-delete-database $user "${user}_wc_db"
    assert_success

    # Neither the exact nor the legacy wildcard grant may survive
    run mysql_root_query "SELECT COUNT(*) FROM mysql.db WHERE Db IN ('${user}_wc_db', '${user}\\\\_wc\\\\_db')"
    assert_output "0"

    mysql_root_query "DROP DATABASE IF EXISTS \`${user}_wcxdb\`"
}

@test "PGSQL: Add database invalid user" {
  if [ -z "$(echo $DB_SYSTEM | grep -w "pgsql")" ]; then
    skip "PostGreSQL is not installed"
  fi
  run v-add-database "$user" "database" "dbuser" "1234ABCD" "pgsql"
  assert_failure $E_INVALID
}

@test "PGSQL: Add database" {
  if [ -z "$(echo $DB_SYSTEM | grep -w "pgsql")" ]; then
    skip "PostGreSQL is not installed"
  fi
  run v-add-user $pguser $pguser $user@hestiacp.com default "Super Test"
  run v-add-database "$pguser" "database" "dbuser" "1234ABCD" "pgsql"
  assert_success
  refute_output
  # validate_database pgsql $pgdatabase $pgdbuser "1234ABCD"
}

@test "PGSQL: Add Database (Duplicate)" {
  if [ -z "$(echo $DB_SYSTEM | grep -w "pgsql")" ]; then
    skip "PostGreSQL is not installed"
  fi
  run v-add-database "$pguser" "database" "dbuser" "1234ABCD" "pgsql"
  assert_failure $E_EXISTS
}

@test "PGSQL: Rebuild Database" {
  if [ -z "$(echo $DB_SYSTEM | grep -w "pgsql")" ]; then
    skip "PostGreSQL is not installed"
  fi
  run v-rebuild-database $pguser $pgdatabase
  assert_success
  refute_output
}

@test "PGSQL: Change database user password" {
  if [ -z "$(echo $DB_SYSTEM | grep -w "pgsql")" ]; then
    skip "PostGreSQL is not installed"
  fi
  run v-change-database-password $pguser $pgdatabase "123456"
  assert_success
  refute_output

  # validate_database pgsql $pgdatabase $pgdbuser "123456"
}

@test "PGSQL: Suspend database" {
  if [ -z "$(echo $DB_SYSTEM | grep -w "pgsql")" ]; then
    skip "PostGreSQL is not installed"
  fi
  run v-suspend-database $pguser $pgdatabase
  assert_success
  refute_output
}

@test "PGSQL: Unsuspend database" {
  if [ -z "$(echo $DB_SYSTEM | grep -w "pgsql")" ]; then
    skip "PostGreSQL is not installed"
  fi
  run v-unsuspend-database $pguser $pgdatabase
  assert_success
  refute_output
}

@test "PGSQL: Change database user" {
  if [ -z "$(echo $DB_SYSTEM | grep -w "pgsql")" ]; then
    skip "PostGreSQL is not installed"
  fi
  skip
  run v-change-database-user $pguser $pgdatabase database
  assert_success
  refute_output
  validate_database pgsql $pgdatabase $pgdatabase 123456
}


@test "PGSQL: Delete database" {
  if [ -z "$(echo $DB_SYSTEM | grep -w "pgsql")" ]; then
    skip "PostGreSQL is not installed"
  fi
  run v-delete-database $pguser $pgdatabase
  assert_success
  refute_output
}

@test "PGSQL: Delete missing database" {
  if [ -z "$(echo $DB_SYSTEM | grep -w "pgsql")" ]; then
    skip "PostGreSQL is not installed"
  fi
  run v-delete-database $pguser $pgdatabase
  assert_failure $E_NOTEXIST
  run v-delete-user $pguser
}

#----------------------------------------------------------#
#                         System                           #
#----------------------------------------------------------#
@test "System: Set/Enable SMTP account for internal mail" {
  run v-add-sys-smtp $domain 587 STARTTLS info@$domain 1234-test noreply@$domain
  assert_success
  refute_output
}

@test "System: Disable SMTP account for internal mail" {
  run v-delete-sys-smtp
  assert_success
  refute_output
}

@test "System: ClamAV accepts a new config" {
    if [ ! -d /run/systemd/system ] || ! systemctl cat clamav-daemon > /dev/null 2>&1; then
        skip "ClamAV is not installed"
    fi
    local config=$(v-list-sys-clamd-config plain) old=/tmp/clamd-5285.old
    cp -p $config $old
    { cat $old; echo '# test-5285'; } > /tmp/clamd-5285.new

    run v-change-sys-service-config /tmp/clamd-5285.new clamd yes
    local saved=$(tail -n1 $config)
    cat $old > $config
    v-restart-service clamav-daemon
    rm -f $old /tmp/clamd-5285.new "$config.vst.back"

    assert_success
    assert_equal "$saved" '# test-5285'
}

@test "System: Set/Enable SMTP relay" {
  run v-add-sys-smtp-relay $domain info@$domain 1234-test 587
  assert_success
  refute_output
  assert_file_exist /etc/exim4/smtp_relay.conf

  run stat -c '%a %U:%G' /etc/exim4/smtp_relay.conf
  assert_output '640 root:Debian-exim'
}

@test "System: Delete SMTP relay" {
  run v-delete-sys-smtp-relay
  assert_success
  refute_output
  assert_file_not_exist /etc/exim4/smtp_relay.conf
}

@test "System: Add Mail DNSBL (Simple Syntax)" {
  run v-add-sys-mail-dnsbl sbl.spamhaus.org
  assert_success
  refute_output
  assert_file_exist $HESTIA/conf/dnsbl.conf
  assert_file_exist /etc/exim4/dnsbl.conf
  assert_file_contains $HESTIA/conf/dnsbl.conf "sbl.spamhaus.org"
  assert_file_contains /etc/exim4/dnsbl.conf "sbl.spamhaus.org"
}

@test "System: Add Mail DNSBL (Complex Syntax)" {
  run v-add-sys-mail-dnsbl zen.spamhaus.org!=127.255.255.252,127.255.255.254,127.255.255.255
  assert_success
  refute_output
  assert_file_contains $HESTIA/conf/dnsbl.conf "zen.spamhaus.org!=127.255.255.252,127.255.255.254,127.255.255.255"
  assert_file_contains /etc/exim4/dnsbl.conf "zen.spamhaus.org!=127.255.255.252,127.255.255.254,127.255.255.255"
}

@test "System: List Mail DNSBL" {
  run v-list-sys-mail-dnsbl plain
  assert_success
  assert_output --partial "sbl.spamhaus.org"
  assert_output --partial "zen.spamhaus.org!=127.255.255.252,127.255.255.254,127.255.255.255"
}

@test "System: Delete Mail DNSBL (Cleanup)" {
  run v-delete-sys-mail-dnsbl sbl.spamhaus.org
  assert_success
  run v-delete-sys-mail-dnsbl zen.spamhaus.org!=127.255.255.252,127.255.255.254,127.255.255.255
  assert_success
}

@test "System: List mail queue" {
  # Queue a bounce and a normal message without delivery and freeze both
  printf 'Subject: bounce\n\ntest\n' | exim -odq -f '<>' nobody@example.invalid
  bounce_id=$(exim -bp | awk '$4 == "<>" {print $3}' | tail -n1)
  printf 'Subject: test\n\ntest\n' | exim -odq -f "info@$domain" alice@example.invalid bob@example.net
  message_id=$(exim -bp | awk -v s="<info@$domain>" '$4 == s {print $3}' | tail -n1)
  refute [ -z "$bounce_id" ]
  refute [ -z "$message_id" ]
  exim -Mf "$bounce_id" "$message_id"
  echo "mail_bounce_id=$bounce_id" >> /tmp/hestia-test-env.sh
  echo "mail_message_id=$message_id" >> /tmp/hestia-test-env.sh

  run v-list-sys-mail-queue json
  assert_success
  echo "$output" | jq -e --arg b "$bounce_id" --arg m "$message_id" --arg d "$domain" '
    .[$b].BOUNCE == "yes" and .[$b].FROZEN == "yes" and .[$b].SENDER_DOMAIN == ""
    and .[$b].RECIPIENT_DOMAINS == "example.invalid"
    and .[$m].BOUNCE == "no" and .[$m].SENDER_DOMAIN == $d
    and .[$m].RECIPIENT_DOMAINS == "example.invalid,example.net"'
  # Only domains, no local parts
  refute_output --partial "nobody@"
  refute_output --partial "alice@"
  refute_output --partial "info@"

  run v-list-sys-mail-queue plain
  assert_success
  assert_line --partial "$message_id"
}

@test "System: Delete mail queue with an invalid message id" {
  run v-delete-sys-mail-queue '1abcDE-000123-AB;id'
  assert_failure $E_INVALID

  run v-delete-sys-mail-queue 1abcDE-000123-AB
  assert_failure $E_NOTEXIST
}

@test "System: Delete frozen bounces from the mail queue" {
  run v-delete-sys-mail-queue bounces
  assert_success
  refute_output

  run v-list-sys-mail-queue json
  assert_success
  echo "$output" | jq -e --arg b "$mail_bounce_id" --arg m "$mail_message_id" \
    '(has($b) | not) and has($m)'
}

@test "System: Delete message from the mail queue" {
  run v-delete-sys-mail-queue "$mail_message_id"
  assert_success
  refute_output

  run bash -c "exim -bp | grep -F '$mail_message_id'"
  assert_failure
}

@test "System: Delete the whole mail queue without prompt" {
  printf 'Subject: test\n\ntest\n' | exim -odq -f "info@$domain" alice@example.invalid
  printf 'Subject: test\n\ntest\n' | exim -odq -f "info@$domain" bob@example.net
  refute [ "$(exim -bpc)" -eq 0 ]

  run v-delete-sys-mail-queue all
  assert_success
  refute_output
  assert_equal "$(exim -bpc)" 0
}

@test "System: Service is not restarted with an invalid config" {
    local new=/tmp/my.cnf-5285 second=/etc/mysql/test-5285/my.cnf
    local config=$(find /etc/my* -name my.cnf | head -n1)
    local before=$(cat $config)
    printf '%s\n[mysqld]\ntest_5285 = 1\n' "$before" > $new
    # Some services have several files: this one already has the new content
    mkdir -p /etc/mysql/test-5285
    cp $new $second
    local pid=$(systemctl show mysql -p MainPID)

    run v-change-sys-service-config $new mysql yes
    local after=$(cat $config) other=$(cat $second)
    rm -rf /etc/mysql/test-5285

    assert_failure $E_INVALID
    assert_output --partial "test_5285"
    assert_equal "$after" "$before"
    assert_equal "$other" "$(cat $new)"
    assert_equal "$(systemctl show mysql -p MainPID)" "$pid"
    rm -f $new
}

@test "System: Service is started again when it refuses its new config" {
    if [ ! -d /run/systemd/system ]; then
        skip "Service restarts are not checked without systemd"
    fi
    # The test of the configuration does not notice the missing directory
    local new=/tmp/my.cnf-5285 up=yes
    local config=$(find /etc/my* -name my.cnf | head -n1)
    local before=$(cat $config)
    printf '%s\n[mysqld]\nsocket = /nonexistent-5285/mysqld.sock\n' "$before" > $new

    run v-change-sys-service-config $new mysql yes
    mysql_root_query 'SELECT 1' > /dev/null 2>&1 || up=no
    # The next tests need the database
    [ "$up" = yes ] || v-restart-service mysql

    assert_failure $E_RESTART
    assert_equal "$(cat $config)" "$before"
    assert_equal "$up" yes
    rm -f $new
}

#----------------------------------------------------------#
#                        Firewall                          #
#----------------------------------------------------------#

@test "Firewall: Add ip to banlist" {
  run v-add-firewall-ban '1.2.3.4' 'HESTIA'
  assert_success
  refute_output

  check_ip_banned '1.2.3.4' 'HESTIA'
}

@test "Firewall: Delete ip to banlist" {
  run v-delete-firewall-ban '1.2.3.4' 'HESTIA'
  assert_success
  refute_output
  check_ip_not_banned '1.2.3.4' 'HESTIA'
}

@test "Firewall: Add ip to banlist for ALL" {
  run v-add-firewall-ban '1.2.3.4' 'HESTIA'
  assert_success
  refute_output
  run v-add-firewall-ban '1.2.3.4' 'MAIL'
  assert_success
  refute_output
  check_ip_banned '1.2.3.4' 'HESTIA'
}

@test "Firewall: Delete ip to banlist CHAIN = ALL" {
  run v-delete-firewall-ban '1.2.3.4' 'ALL'
  assert_success
  refute_output
  check_ip_not_banned '1.2.3.4' 'HESTIA'
}

@test "Test Whitelist Fail2ban" {

echo   "1.2.3.4" >> $HESTIA/data/firewall/excludes.conf
  run v-add-firewall-ban '1.2.3.4' 'HESTIA'
  rm $HESTIA/data/firewall/excludes.conf
  check_ip_not_banned '1.2.3.4' 'HESTIA'
}

@test "Test create ipset" {
  run v-add-firewall-ipset "country-nl" "https://raw.githubusercontent.com/ipverse/rir-ip/master/country/nl/ipv4-aggregated.txt" v4 yes
  assert_success
  refute_output
}

@test "Create firewall with Ipset" {
  run v-add-firewall-rule 'DROP' 'ipset:country-nl' '8083,22' 'TCP' 'Test'
  assert_success
  refute_output
}

@test "List firewall rules" {
  run v-list-firewall csv
  assert_success
  assert_line --partial '11,DROP,TCP,8083,22,ipset:country-nl'

}

@test "Delete firewall with Ipset" {
  run v-delete-firewall-rule '11'
  assert_success
  refute_output
}

@test "Test delete ipset" {
  run v-delete-firewall-ipset "country-nl"
  assert_success
  refute_output
}

@test "Firewall: Add ipv6 to banlist" {
  run v-add-firewall-ban '2001:db8::bad' 'HESTIA'
  assert_success
  refute_output

  check_ip_banned '2001:db8::bad' 'HESTIA'
}

@test "Firewall: Add ipv6 to banlist (address of a whole network)" {
  for address in '::ffff:192.0.2.1' 'fe80::1' 'ff02::1' '::'; do
    run v-add-firewall-ban "$address" 'HESTIA'
    assert_failure $E_INVALID
  done
}

@test "Firewall: Delete ipv6 from banlist" {
  run v-delete-firewall-ban '2001:db8::bad' 'HESTIA'
  assert_success
  refute_output
  check_ip_not_banned '2001:db8::bad' 'HESTIA'
}

@test "Firewall: ipv6 firewall keeps ICMPv6 open" {
  [ ! -f "$HESTIA/data/firewall/rules6.conf" ] && skip
  [ ! -d /proc/sys/net/ipv6 ] && skip

  run v-update-firewall
  assert_success

  # Neighbor discovery must never be blocked
  run ip6tables -S INPUT
  assert_success
  assert_output --partial "--icmpv6-type 135"
  assert_output --partial "--icmpv6-type 136"
  assert_output --partial "-i lo -j ACCEPT"
  # DHCPv6 replies
  assert_output --partial "--dport 546"
}

@test "Firewall: ipv6 ban is restored by firewall update" {
  [ ! -f "$HESTIA/data/firewall/rules6.conf" ] && skip
  [ -z "$FIREWALL_EXTENSION" ] && skip

  run v-add-firewall-ban '2001:db8::bad' 'HESTIA'
  assert_success

  run v-update-firewall
  assert_success

  # IPv6 bans block the /64 of the address
  run ip6tables -S fail2ban-HESTIA
  assert_success
  assert_output --partial "2001:db8::/64"

  run v-delete-firewall-ban '2001:db8::bad' 'HESTIA'
  assert_success
}

@test "Firewall: ipv6 network stays banned while an address of it is banned" {
  [ ! -f "$HESTIA/data/firewall/rules6.conf" ] && skip
  [ -z "$FIREWALL_EXTENSION" ] && skip

  run v-add-firewall-ban '2001:db8::bad:1' 'HESTIA'
  assert_success
  run v-add-firewall-ban '2001:db8::bad:2' 'HESTIA'
  assert_success

  run v-delete-firewall-ban '2001:db8::bad:1' 'HESTIA'
  assert_success
  run ip6tables -S fail2ban-HESTIA
  assert_output --partial "2001:db8::/64"

  run v-delete-firewall-ban '2001:db8::bad:2' 'HESTIA'
  assert_success
  run ip6tables -S fail2ban-HESTIA
  refute_output --partial "2001:db8::/64"
}

@test "Firewall: Add ipv6 firewall rule" {
  run v-add-firewall-rule-ipv6 'DROP' '2001:db8::1' '2222' 'TCP' 'Test IPv6' '101'
  assert_success
  refute_output
}

@test "Firewall: Add ipv6 firewall rule (invalid prefix)" {
  for source in '::/0;touch /tmp/hestia-pwned6;' '2001:db8::/' '2001:db8::/-1' '2001:db8::/129' '2001:db8::/64/1'; do
    run v-add-firewall-rule-ipv6 'ACCEPT' "$source" '8888' 'TCP'
    assert_failure $E_INVALID
  done
  assert_file_not_exist /tmp/hestia-pwned6
}

@test "Firewall: List ipv6 firewall rules" {
  run v-list-firewall-ipv6 csv
  assert_success
  assert_line --partial '101,DROP,TCP,2222,2001:db8::1,"Test IPv6"'
}

@test "Firewall: Delete ipv6 firewall rule" {
  run v-delete-firewall-rule-ipv6 '101'
  assert_success
  refute_output
}

#----------------------------------------------------------#
#                         PACKAGE                          #
#----------------------------------------------------------#

@test "Package: Add web domain aliases one by one when the alias limit is 1" {
    sed "s/^WEB_ALIASES=.*/WEB_ALIASES='1'/" $HESTIA/data/packages/default.pkg > /tmp/package-onealias
    run v-add-user-package /tmp/package-onealias onealias
    rm /tmp/package-onealias
    assert_success
    refute_output

    run v-change-user-package $user onealias
    assert_success
    refute_output

    run v-add-web-domain $user "onealias-$rootdomain" '' yes none
    assert_success
    refute_output

    run v-add-web-domain-alias $user "onealias-$rootdomain" "a1.onealias-$rootdomain"
    assert_success
    refute_output

    # Existing aliases count towards the limit, not only the new one
    run v-add-web-domain-alias $user "onealias-$rootdomain" "a2.onealias-$rootdomain"
    assert_failure $E_LIMIT
    assert_output --partial "WEB_ALIASES limit is reached"

    run grep "^DOMAIN='onealias-$rootdomain'" $HESTIA/data/users/$user/web.conf
    assert_success
    assert_output --partial " ALIAS='a1.onealias-$rootdomain' "

    run v-delete-web-domain $user "onealias-$rootdomain"
    assert_success
    refute_output

    # The user is moved back to the default package
    run v-delete-user-package onealias
    assert_success
    refute_output
}

@test "Package: Create new Package" {
    cp $HESTIA/data/packages/default.pkg /tmp/package
    run v-add-user-package /tmp/package hestiatest
    assert_success
    refute_output
}

@test "Package: Assign user to new Package" {
    mail_ssl=$(grep "^U_MAIL_SSL=" $HESTIA/data/users/$user/user.conf)
    run v-change-user-package  $user hestiatest
    assert_success
    refute_output
    # The usage counters must survive the package change
    run grep "^U_MAIL_SSL=" $HESTIA/data/users/$user/user.conf
    assert_success
    assert_output "$mail_ssl"
}

@test "Package: Create new package (Duplicate)" {
    sed -i "s/BANDWIDTH='unlimited'/BANDWIDTH='100'/g" /tmp/package
    run v-add-user-package /tmp/package hestiatest
    assert_failure $E_EXISTS
}

@test "Package: Update new Package" {
    sed -i "s/BANDWIDTH='unlimited'/BANDWIDTH='100'/g" /tmp/package
    run v-add-user-package /tmp/package hestiatest yes
    assert_success
    refute_output
}

@test "Package: Update package of user" {
    run v-change-user-package  $user hestiatest
    assert_success
    refute_output
    run grep "BANDWIDTH='100'" $HESTIA/data/users/$user/user.conf
    assert_success
    assert_output --partial "100"
}

@test "Package: Copy package Not Exists" {
  run v-copy-user-package hestiadoesnotexists hestiatest2
  assert_failure $E_NOTEXIST
}

@test "Package: Copy package" {
  run v-copy-user-package hestiatest hestiatest2
  assert_success
  refute_output
}

@test "Package: Copy package Exists" {
  run v-copy-user-package hestiatest hestiatest2
  assert_failure $E_EXISTS
}

@test "Package: Delete package" {
    run v-delete-user-package hestiatest
    run v-delete-user-package hestiatest2
    rm /tmp/package
    assert_success
    refute_output
    run grep "BANDWIDTH='unlimited'" $HESTIA/data/users/$user/user.conf
    assert_success
    assert_output --partial "unlimited"
}

@test "Package: Assign user to package with 0 web aliases" {
    sed "s/^WEB_ALIASES=.*/WEB_ALIASES='0'/" $HESTIA/data/packages/default.pkg > /tmp/package-noalias
    run v-add-user-package /tmp/package-noalias noalias
    rm /tmp/package-noalias
    assert_success
    refute_output

    run v-change-user-package $user noalias
    assert_success
    refute_output

    run grep "^WEB_ALIASES=" $HESTIA/data/users/$user/user.conf
    assert_success
    assert_output "WEB_ALIASES='0'"
}

@test "Package: Add web domain without aliases when the alias limit is 0" {
    run v-add-web-domain $user "noalias.$domain"
    assert_success
    refute_output

    run v-delete-web-domain $user "noalias.$domain"
    assert_success
    refute_output
}

@test "Package: Add apex web domain without default alias when the alias limit is 0" {
    run v-add-web-domain $user "noalias-$rootdomain"
    assert_success
    refute_output

    # www.$domain must not be added as it would exceed the limit
    run grep "^DOMAIN='noalias-$rootdomain'" $HESTIA/data/users/$user/web.conf
    assert_success
    assert_output --partial " ALIAS='' "

    run v-delete-web-domain $user "noalias-$rootdomain"
    assert_success
    refute_output
}

@test "Package: Add web domain with an alias when the alias limit is 0" {
    run v-add-web-domain $user "noalias.$domain" '' yes "www.noalias.$domain"
    assert_failure $E_LIMIT
    assert_output --partial "WEB_ALIASES limit is reached"

    # The domain must not be created when the limit check fails
    run v-list-web-domain $user "noalias.$domain"
    assert_failure $E_NOTEXIST
}

@test "Package: Delete package with 0 web aliases" {
    run v-delete-user-package noalias
    assert_success
    refute_output

    # The user is moved back to the default package
    run grep "^PACKAGE=" $HESTIA/data/users/$user/user.conf
    assert_success
    assert_output "PACKAGE='default'"
}

#----------------------------------------------------------#
#                         Backup user                      #
#----------------------------------------------------------#

@test "Backup: Backup user" {
  run v-backup-user $user
  assert_success
}

@test "Backup: List Backups" {
  run v-list-user-backups $user plain
  assert_success
  assert_output --partial "$user"
}

@test "Backup: Invalid backup name" {
  run v-delete-user-backup $user "../../etc/passwd"
  assert_failure $E_INVALID
  assert_output --partial 'Error: invalid backup format'

  run v-delete-user-backup $user "$user.2026-12-03.tar;id"
  assert_failure $E_INVALID
  assert_output --partial 'Error: invalid backup format'
}

@test "Backup: Delete backups" {
  run v-delete-user-backup $user $(v-list-user-backups $user plain | cut -f1)
  assert_success
  run rm /backup/$user.log
}

#----------------------------------------------------------#
#                  Backup exclusions                       #
#----------------------------------------------------------#

@test "Backup Exclusions: Domain with subpaths is allowed" {
  echo "WEB='$domain:public_html/cache/:public_html/tmp/'
DNS=''
MAIL=''
DB=''
CRON=''
USER=''" > /tmp/backup_exclusions_valid
  run v-update-user-backup-exclusions $user /tmp/backup_exclusions_valid
  assert_success
  rm -f /tmp/backup_exclusions_valid

  run v-list-user-backup-exclusions $user shell
  assert_success
  assert_output --partial "$domain:public_html/cache/:public_html/tmp/"
}

@test "Backup Exclusions: Wildcard for all is allowed" {
  echo "WEB='*'
DNS=''
MAIL=''
DB=''
CRON=''
USER=''" > /tmp/backup_exclusions_wildcard
  run v-update-user-backup-exclusions $user /tmp/backup_exclusions_wildcard
  assert_success
  rm -f /tmp/backup_exclusions_wildcard

  run v-list-user-backup-exclusions $user shell
  assert_success
  assert_output --partial "WEB:            *"
}

@test "Backup Exclusions: Mail domain with mailbox exclusions is allowed" {
  echo "WEB=''
DNS=''
MAIL='$domain:info:support'
DB=''
CRON=''
USER=''" > /tmp/backup_exclusions_mail
  run v-update-user-backup-exclusions $user /tmp/backup_exclusions_mail
  assert_success
  rm -f /tmp/backup_exclusions_mail

  run v-list-user-backup-exclusions $user shell
  assert_success
  assert_output --partial "$domain:info:support"
}

@test "Backup Exclusions: Database name is allowed" {
  echo "WEB=''
DNS=''
MAIL=''
DB='$database'
CRON=''
USER=''" > /tmp/backup_exclusions_db
  run v-update-user-backup-exclusions $user /tmp/backup_exclusions_db
  assert_success
  rm -f /tmp/backup_exclusions_db

  run v-list-user-backup-exclusions $user shell
  assert_success
  assert_output --partial "$database"
}

@test "Backup Exclusions: Database entry with domain-style colon is rejected" {
  echo "WEB=''
DNS=''
MAIL=''
DB='$database:cache'
CRON=''
USER=''" > /tmp/backup_exclusions_db_invalid
  run v-update-user-backup-exclusions $user /tmp/backup_exclusions_db_invalid
  assert_failure $E_INVALID
  rm -f /tmp/backup_exclusions_db_invalid
}

@test "Backup Exclusions: User directory name is allowed" {
  echo "WEB=''
DNS=''
MAIL=''
DB=''
CRON=''
USER='backups/old'" > /tmp/backup_exclusions_userdir
  run v-update-user-backup-exclusions $user /tmp/backup_exclusions_userdir
  assert_success
  rm -f /tmp/backup_exclusions_userdir

  run v-list-user-backup-exclusions $user shell
  assert_success
  assert_output --partial "backups/old"
}

@test "Backup Exclusions: User directory with domain-style colon is rejected" {
  echo "WEB=''
DNS=''
MAIL=''
DB=''
CRON=''
USER='$domain:cache'" > /tmp/backup_exclusions_userdir_invalid
  run v-update-user-backup-exclusions $user /tmp/backup_exclusions_userdir_invalid
  assert_failure $E_INVALID
  rm -f /tmp/backup_exclusions_userdir_invalid
}

@test "Backup Exclusions: DNS bare domain is allowed" {
  echo "WEB=''
DNS='$domain'
MAIL=''
DB=''
CRON=''
USER=''" > /tmp/backup_exclusions_dns
  run v-update-user-backup-exclusions $user /tmp/backup_exclusions_dns
  assert_success
  rm -f /tmp/backup_exclusions_dns
}

@test "Backup Exclusions: DNS with colon segment is rejected (no record-level exclusion exists)" {
  echo "WEB=''
DNS='$domain:record1'
MAIL=''
DB=''
CRON=''
USER=''" > /tmp/backup_exclusions_dns_invalid
  run v-update-user-backup-exclusions $user /tmp/backup_exclusions_dns_invalid
  assert_failure $E_INVALID
  rm -f /tmp/backup_exclusions_dns_invalid
}

@test "Backup Exclusions: CRON wildcard is allowed" {
  echo "WEB=''
DNS=''
MAIL=''
DB=''
CRON='*'
USER=''" > /tmp/backup_exclusions_cron
  run v-update-user-backup-exclusions $user /tmp/backup_exclusions_cron
  assert_success
  rm -f /tmp/backup_exclusions_cron

  run v-list-user-backup-exclusions $user shell
  assert_success
  assert_output --partial "CRON:           *"
}

@test "Backup Exclusions: CRON non-wildcard value is rejected (no per-job exclusion exists)" {
  echo "WEB=''
DNS=''
MAIL=''
DB=''
CRON='some-job'
USER=''" > /tmp/backup_exclusions_cron_invalid
  run v-update-user-backup-exclusions $user /tmp/backup_exclusions_cron_invalid
  assert_failure $E_INVALID
  rm -f /tmp/backup_exclusions_cron_invalid
}

@test "Backup Exclusions: Embedded newline / PATH injection is rejected" {
  printf "WEB='domain1.test\nPATH=/tmp/fakebin:/usr/local/hestia/bin\nMARKER_END'\n" > /tmp/backup_exclusions_path
  run v-update-user-backup-exclusions $user /tmp/backup_exclusions_path
  assert_failure $E_INVALID
  rm -f /tmp/backup_exclusions_path
}

@test "Backup Exclusions: Path traversal is rejected" {
  echo "WEB='$domain:public_html/../../../etc'
DNS=''
MAIL=''
DB=''
CRON=''
USER=''" > /tmp/backup_exclusions_traversal
  run v-update-user-backup-exclusions $user /tmp/backup_exclusions_traversal
  assert_failure $E_INVALID
  rm -f /tmp/backup_exclusions_traversal
}

@test "Backup Exclusions: Leading dash (tar flag injection) is rejected" {
  echo "WEB='$domain:--checkpoint=1'
DNS=''
MAIL=''
DB=''
CRON=''
USER=''" > /tmp/backup_exclusions_dash
  run v-update-user-backup-exclusions $user /tmp/backup_exclusions_dash
  assert_failure $E_INVALID
  rm -f /tmp/backup_exclusions_dash
}

@test "Backup Exclusions: Unknown key is rejected" {
  echo "WEB=''
EVIL='x'" > /tmp/backup_exclusions_unknownkey
  run v-update-user-backup-exclusions $user /tmp/backup_exclusions_unknownkey
  assert_failure $E_INVALID
  rm -f /tmp/backup_exclusions_unknownkey
}

@test "Backup Exclusions: Clean up" {
  run v-delete-user-backup-exclusions $user
  assert_success
}

#----------------------------------------------------------#
#                       Suspend user                       #
#----------------------------------------------------------#

# Needed for testing suspension of users and for changing ownership of databases
@test "Suspend: Add database" {
    run v-add-database $user database dbuser 1234 mysql
    assert_success
    refute_output
    # validate_database mysql database_name database_user password
    validate_database mysql $database $dbuser 1234
}

@test "Inventory: List users with domains and databases" {
    run v-list-sys-inventory json
    assert_success
    echo "$output" | jq -e --arg u "$user" --arg d "$domain" --arg db "$database" '
        .[$u].SUSPENDED == "no"
        and .[$u].PACKAGE != ""
        and (.[$u].U_DISK | test("^[0-9]+$"))
        and .[$u].WEB[$d].SUSPENDED == "no"
        and (.[$u].MAIL[$d].ACCOUNTS | test("^[0-9]+$"))
        and .[$u].DNS[$d].SUSPENDED == "no"
        and .[$u].DB[$db].TYPE == "mysql"'

    # The certificate expiry is set for domains with SSL
    ssl=$(echo "$output" | jq -r --arg u "$user" --arg d "$domain" '.[$u].WEB[$d].SSL')
    if [ "$ssl" = "yes" ]; then
        echo "$output" | jq -e --arg u "$user" --arg d "$domain" \
            '.[$u].WEB[$d].SSL_NOT_AFTER | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$")'
    fi

    # No contact data
    refute_output --partial "CONTACT"
    refute_output --partial "@"
}

@test "Inventory: List users in plain format" {
    run v-list-sys-inventory plain
    assert_success
    tab=$'\t'
    assert_line --regexp "^$user${tab}user${tab}$user${tab}no${tab}"
    assert_line "$user${tab}db${tab}$database${tab}no${tab}mysql"
}

@test "Inventory: Invalid format" {
    run v-list-sys-inventory csv
    assert_failure $E_INVALID
}

@test "Suspend: Suspend user" {
    run v-suspend-user $user
    assert_success
}

@test "Inventory: Suspended user" {
    run v-list-sys-inventory json
    assert_success
    echo "$output" | jq -e --arg u "$user" --arg d "$domain" \
        '.[$u].SUSPENDED == "yes" and .[$u].WEB[$d].SUSPENDED == "yes"'
}

@test "Suspend: Check if login is disabled" {
    run v-get-user-salt $user
    assert_failure $E_SUSPENDED
}

@test "Suspend: Check if web domain is disabled" {
    run v-list-web-domain $user $domain
    assert_success
    assert_output --regexp "SUSPENDED:[[:space:]]+yes"
}

@test "Suspend: Check if mail domain is disabled" {
    run v-list-mail-domain $user $domain
    assert_success
    assert_output --regexp "SUSPENDED:[[:space:]]+yes"
}

@test "Suspend: Check if database is disabled" {
    run v-list-database $user $database
    assert_success
    assert_output --regexp "SUSPENDED:[[:space:]]+yes"
}

@test "Unsuspend: Unsuspend user" {
    run v-unsuspend-user $user
    assert_success
}

@test "Unsuspend: Check if login is enabled" {
    run v-get-user-salt $user
    assert_success
}

@test "Unsuspend: Check if web domain is enabled" {
    run v-list-web-domain $user $domain
    assert_success
    assert_output --regexp "SUSPENDED:[[:space:]]+no"
}

@test "Unsuspend: Check if mail domain is enabled" {
    run v-list-mail-domain $user $domain
    assert_success
    assert_output --regexp "SUSPENDED:[[:space:]]+no"
}

@test "Unsuspend: Check if database is enabled" {
    run v-list-database $user $database
    assert_success
    assert_output --regexp "SUSPENDED:[[:space:]]+no"
}


#----------------------------------------------------------#
#                  Change owner scripts                    #
#----------------------------------------------------------#

@test "Change: Change domain owner" {
    run v-add-mail-account $user $domain autoreply "$(generate_password)"
    assert_success
    run v-add-mail-account-autoreply $user $domain autoreply 'Out of office'
    assert_success

    run v-change-domain-owner $domain $user2
    assert_success
}

@test "Change: Website is served after the change of owner" {
    local moved=moved.$domain
    run v-add-web-domain $user $moved
    assert_success
    echo -e "<?php\necho 'Hestia Test:'.(4*3);" > $HOMEDIR/$user/web/$moved/public_html/php-test.php

    run v-change-domain-owner $moved $user2
    assert_success
    validate_web_domain $user2 $moved 'Hestia Test:12' 'php-test.php'

    run v-delete-web-domain $user2 $moved
    assert_success
}

@test "Change: Autoreply message moves with the domain" {
    run v-list-mail-account-autoreply $user2 $domain autoreply plain
    assert_success
    assert_output --partial 'Out of office'
    assert_file_contains $HOMEDIR/$user2/conf/mail/$domain/autoreply.autoreply.msg 'Out of office'
    assert_file_not_exist $HESTIA/data/users/$user/mail/autoreply@$domain.msg
}

@test "Change: Change database owner" {
    run v-change-database-owner $database $user2
    assert_success
    validate_database mysql test-5286_database test-5286_dbuser 1234
}

@test "Change: Delete database" {
    run v-delete-database $user2 test-5286_database
    assert_success
    refute_output
}

#----------------------------------------------------------#
#                         CLEANUP                          #
#----------------------------------------------------------#

@test "Mail: Delete domain" {
    # Senders that already got an autoreply
    touch "/var/spool/exim4/autoreply.test@$domain"

    run v-delete-mail-domain $user2 $domain
    assert_success
    refute_output
    assert_file_not_exist "/var/spool/exim4/autoreply.test@$domain"
}

@test "DNS: Delete domain" {
    run v-delete-dns-domain $user2 $domain
    assert_success
    refute_output
}

@test "WEB: Delete domain" {
    run v-delete-web-domain $user2 $domain
    assert_success
    refute_output
}

@test "Delete user" {
    # Jobs of the user, in the formats of the v-schedule-user-* commands
    local queue=$HESTIA/data/queue/backup.pipe
    cp -p $queue /tmp/backup.pipe-5285
    v-schedule-user-backup $user > /tmp/schedule-5285 2>&1
    local scheduled=$(cat $queue)
    echo "[ -d $HESTIA/data/users/$user ] && nice -n 19 ionice -c 3 $BIN/v-restore-user $user $user.tar \\* no no no no no yes >> $HESTIA/log/restore.log 2>&1" >> $queue
    echo "$BIN/v-restore-user-restic '$user' 'abcd1234' '*' '*' '*' '*' 'yes' 'yes' 'yes' >> $HESTIA/log/restore.log 2>&1" >> $queue
    # Other users, their names end or start the same way
    echo "$BIN/v-backup-user x$user yes >> $HESTIA/log/backup.log 2>&1" >> $queue
    echo "$BIN/v-backup-user $user-x yes >> $HESTIA/log/backup.log 2>&1" >> $queue

    run v-delete-user $user
    # Put the queue back before the checks, no test job may stay in it
    local jobs=$(cat $queue)
    cat /tmp/backup.pipe-5285 > $queue
    rm -f /tmp/backup.pipe-5285
    assert_success
    refute_output

    # v-schedule-user-backup only adds its job to the queue
    run echo "$scheduled"
    assert_output --partial "v-backup-user $user yes"
    run cat /tmp/schedule-5285
    refute_output
    rm -f /tmp/schedule-5285

    # Only the jobs of the deleted user are gone
    run echo "$jobs"
    refute_output --partial " $user "
    refute_output --partial "'$user'"
    assert_output --partial "v-backup-user x$user yes"
    assert_output --partial "v-backup-user $user-x yes"
}

@test "Delete user2" {
    run v-delete-user $user2
    assert_success
    refute_output
}

@test "Ip: Delete the test IP" {
    run v-delete-sys-ip 198.18.0.125
    assert_success
    refute_output
}

@test 'assert()' {
  touch '/var/log/test.log'
  assert [ -e '/var/log/test.log' ]
}

#----------------------------------------------------------#
#  Similar domain names: a dot must only match a dot       #
#----------------------------------------------------------#

# Names of two domains that only differ in "." and "-". The dotted one comes
# first in the configuration files, so a pattern match returns the other one.
function similar_domains() {
    user=similar-5285
    user2=similar-5286
    dot=lit.5285.hestiacp.com
    dash=lit-5285.hestiacp.com
    data=$HESTIA/data/users/$user
}

@test "Similar domains: Add web, DNS and mail domains" {
    similar_domains
    run v-add-user $user "$(generate_password)" $user@hestiacp.com default "Similar Domains"
    assert_success
    for name in $dot $dash; do
        run v-add-web-domain $user $name
        assert_success
        refute_output
        run v-add-dns-domain $user $name 198.18.0.125
        assert_success
        refute_output
        run v-add-mail-domain $user $name
        assert_success
        refute_output
    done
}

@test "Similar domains: Suspend only changes one domain" {
    similar_domains
    run v-suspend-web-domain $user $dash
    assert_success
    run v-list-web-domain $user $dot json
    assert_success
    refute_output --partial 'Warning'
    assert_output --partial '"SUSPENDED": "no"'
    run v-unsuspend-web-domain $user $dot
    assert_failure $E_UNSUSPENDED
    run v-unsuspend-web-domain $user $dash
    assert_success
}

@test "Similar domains: Delete FastCGI cache" {
    if [ "$WEB_SYSTEM" != "nginx" ]; then
        skip "FastCGI cache needs nginx as web server"
    fi
    similar_domains
    run v-add-fastcgi-cache $user $dot 5s
    assert_success
    run v-add-fastcgi-cache $user $dash 5s
    assert_success
    run v-delete-fastcgi-cache $user $dot
    assert_success
    run grep -cF "keys_zone=$dash:" /etc/nginx/conf.d/fastcgi_cache_pool.conf
    assert_output '1'
    run nginx -t
    assert_success
    run v-delete-fastcgi-cache $user $dash
    assert_success
}

@test "Similar domains: Backup exclusion" {
    similar_domains
    printf "WEB='%s'\nDNS='%s'\nMAIL='%s'\n" $dash $dash $dash > /tmp/similar-5285-exclusions
    run v-update-user-backup-exclusions $user /tmp/similar-5285-exclusions
    assert_success
    rm -f /tmp/similar-5285-exclusions
    run v-backup-user $user
    assert_success
    backup=$(ls -t $BACKUP/$user.*.tar | head -n1)
    run tar -tf "$backup"
    for type in web dns mail; do
        assert_output --partial "./$type/$dot/"
        refute_output --partial "./$type/$dash/"
    done
    rm -f "$backup"
}

@test "Similar domains: Rename web domain" {
    similar_domains
    run v-change-web-domain-name $user $dot new.5285.hestiacp.com
    assert_success
    run grep -o "^DOMAIN='[^']*'" $data/web.conf
    assert_output "$(printf "DOMAIN='%s'\n" new.5285.hestiacp.com $dash)"
    run v-change-web-domain-name $user new.5285.hestiacp.com $dot
    assert_success
}

@test "Similar domains: Delete web, DNS and mail domain" {
    similar_domains
    run v-rebuild-dns-domain $user $dot no
    assert_success
    assert_file_contains /etc/bind/named.conf "/dns/$dash.db"

    run v-delete-web-domain $user $dot
    assert_success
    refute_output
    run v-delete-dns-domain $user $dot
    assert_success
    refute_output
    run v-delete-mail-domain $user $dot
    assert_success
    refute_output

    for conf in web dns mail; do
        run grep -o "^DOMAIN='[^']*'" $data/$conf.conf
        assert_output "DOMAIN='$dash'"
    done
    run grep -c "/$user/conf/dns/" /etc/bind/named.conf
    assert_output '1'
    assert_file_contains /etc/bind/named.conf "/dns/$dash.db"
}

@test "Similar domains: Change domain owner" {
    similar_domains
    run v-add-user $user2 "$(generate_password)" $user2@hestiacp.com default "Similar Domains"
    assert_success
    # The dotted domain comes after the other one here
    run v-add-web-domain $user $dot
    assert_success
    run v-add-dns-domain $user $dot 198.18.0.125
    assert_success
    run v-add-mail-domain $user $dot
    assert_success
    run v-change-domain-owner $dot $user2
    assert_success
    for conf in web dns mail; do
        run grep -o "^DOMAIN='[^']*'" $data/$conf.conf
        assert_output "DOMAIN='$dash'"
        run grep -o "^DOMAIN='[^']*'" $HESTIA/data/users/$user2/$conf.conf
        assert_output "DOMAIN='$dot'"
    done
}

@test "Similar domains: Delete users" {
    similar_domains
    run v-delete-user $user
    assert_success
    run v-delete-user $user2
    assert_success
    # A domain that Hestia lost track of leaves its configuration behind
    run bash -c "ls /etc/nginx/conf.d/domains/ /etc/apache2/conf.d/domains/ 2> /dev/null | grep 'lit.5285'"
    assert_output ''
}
