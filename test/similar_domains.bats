#!/usr/bin/env bats

# Domains whose names only differ in "." and "-"
#
# This file is self contained: it creates its own users and domains and removes
# them again.

if [ "${PATH#*/usr/local/hestia/bin*}" = "$PATH" ]; then
    . /etc/profile.d/hestia.sh
fi

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'
load 'test_helper/bats-file/load'

function setup() {
    HESTIA=/usr/local/hestia
    source $HESTIA/func/main.sh
    source $HESTIA/conf/hestia.conf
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
