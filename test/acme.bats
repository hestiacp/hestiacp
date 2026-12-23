#!/usr/bin/env bats

# Tests for v-add-acme-domain and the ACME CA registry against Pebble, the
# ACME test server of Let's Encrypt. Pebble must answer at
# $PEBBLE_DIRECTORY (default https://pebble:14000/dir) with challenge
# validation switched off (PEBBLE_VA_ALWAYS_VALID=1), External Account Binding
# required for kid-1 and its root certificate in $PEBBLE_CA_BUNDLE.
# See .github/workflows/pr-docker-bats.yml for how CI starts it.

if [ "${PATH#*/usr/local/hestia/bin*}" = "$PATH" ]; then
    . /etc/profile.d/hestia.sh
fi

load 'test_helper/bats-support/load'
load 'test_helper/bats-assert/load'
load 'test_helper/bats-file/load'

function setup() {
    if [ ! -f /tmp/hestia-acme-env.sh ]; then
        echo "user=acme-$(head /dev/urandom | tr -dc 0-9 | head -c4)" > /tmp/hestia-acme-env.sh
        echo 'domain=acme-test.hestia.test' >> /tmp/hestia-acme-env.sh
        echo 'zone=acme-zone.test' >> /tmp/hestia-acme-env.sh
        echo "ca=pebble" >> /tmp/hestia-acme-env.sh
    fi
    source /tmp/hestia-acme-env.sh
    # v-add-acme-domain checks that http-01 names resolve: use /etc/hosts
    # rather than a public wildcard DNS service
    if ! grep -q " $domain " /etc/hosts; then
        echo "127.0.0.1 $domain www.$domain le.$domain mail.$domain webmail.$domain # hestia-acme-test" >> /etc/hosts
    fi
    source $HESTIA/func/main.sh
    source $HESTIA/conf/hestia.conf
    source $HESTIA/func/ip.sh
    PEBBLE_DIRECTORY=${PEBBLE_DIRECTORY:-https://pebble:14000/dir}
    PEBBLE_CA_BUNDLE=${PEBBLE_CA_BUNDLE:-/etc/ssl/pebble.minica.pem}
    PEBBLE_EAB_KID=${PEBBLE_EAB_KID:-kid-1}
    PEBBLE_EAB_HMAC_KEY=${PEBBLE_EAB_HMAC_KEY:-zWNDZM6eQGHWpSRTPal5eIUYFTu7EajVIoguysqZ9wG44nMEtx3MUAsUDkMTQ12W}
    ip=$(ls $HESTIA/data/ips | grep -v : | head -n1)
}

@test "[ ACME ] Presets are listed" {
    run v-list-sys-acme-ca json
    assert_success
    assert_output --partial '"letsencrypt"'
    assert_output --partial '"zerossl"'
    assert_output --partial '"google"'
    refute_output --partial 'EAB_HMAC_KEY'
}

@test "[ ACME ] Split chain with and without blank lines between certificates" {
    source $HESTIA/func/acme.sh
    tmp=$(mktemp -d)
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout $tmp/k1 -subj /CN=leaf -days 1 -out $tmp/leaf.pem 2> /dev/null
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout $tmp/k2 -subj /CN=inter -days 1 -out $tmp/inter.pem 2> /dev/null
    cat $tmp/leaf.pem $tmp/inter.pem > $tmp/nogap.pem
    { cat $tmp/leaf.pem; echo; cat $tmp/inter.pem; } > $tmp/gap.pem

    for chain in nogap gap; do
        echo old > $tmp/c.crt
        echo old > $tmp/c.ca
        run acme_split_chain $tmp/$chain.pem $tmp/c.crt $tmp/c.ca
        assert_success
        # RFC2253: the same output with every OpenSSL version
        run openssl x509 -in $tmp/c.crt -noout -subject -nameopt RFC2253
        assert_output 'subject=CN=leaf'
        run openssl x509 -in $tmp/c.ca -noout -subject -nameopt RFC2253
        assert_output 'subject=CN=inter'
    done

    # Leaf only: the CA file is emptied
    echo old > $tmp/c.ca
    run acme_split_chain $tmp/leaf.pem $tmp/c.crt $tmp/c.ca
    assert_success
    assert_file_empty $tmp/c.ca

    : > $tmp/empty.pem
    run acme_split_chain $tmp/empty.pem $tmp/c.crt $tmp/c.ca
    assert_failure
    rm -rf $tmp
}

@test "[ ACME ] Failed ARI request is unknown, not renew now" {
    source $HESTIA/func/acme.sh
    acme_directory_load() { :; }
    acme_ari_cert_id() { echo test-id; }
    ACME_URL_RENEWAL_INFO=https://ca.invalid/renewalInfo
    ACME_CACHE_DIR=$(mktemp -d)

    # Endpoint unreachable
    acme_curl() { return 22; }
    run acme_ari_should_renew /dev/null
    assert_output 'unknown'
    assert_file_not_exists $ACME_CACHE_DIR/ari/test-id

    # Certificate the CA doesn't know
    acme_curl() { echo '{"type":"urn:ietf:params:acme:error:malformed"}'; }
    run acme_ari_should_renew /dev/null
    assert_output 'unknown'

    acme_curl() { echo '{"suggestedWindow":{"start":"2099-01-01T00:00:00Z","end":"2099-01-02T00:00:00Z"}}'; }
    run acme_ari_should_renew /dev/null
    assert_output 'no'
    rm -rf $ACME_CACHE_DIR
}

@test "[ ACME ] Reject CA with http directory" {
    run v-add-sys-acme-ca bad Bad http://example.com/dir
    assert_failure $E_INVALID
}

@test "[ ACME ] Add Pebble CA" {
    run v-add-sys-acme-ca $ca 'Pebble' "$PEBBLE_DIRECTORY" '' yes "$PEBBLE_CA_BUNDLE"
    assert_success
    refute_output

    run v-add-sys-acme-ca $ca 'Pebble' "$PEBBLE_DIRECTORY" '' yes "$PEBBLE_CA_BUNDLE"
    assert_failure $E_EXISTS
}

@test "[ ACME ] Default CA can't need missing EAB credentials" {
    run v-change-sys-acme-default-ca $ca
    assert_failure $E_INVALID
}

@test "[ User ] Create user" {
    run v-add-user $user $user $user@hestiacp.com default "ACME Test"
    assert_success
    refute_output
}

@test "[ Web ] Create web domain" {
    run v-add-web-domain $user $domain $ip yes "www.$domain"
    assert_success
    refute_output
}

@test "[ ACME ] Certificate fails without EAB credentials" {
    run v-add-acme-domain $user $domain "www.$domain" '' ecdsa-256 $ca
    assert_failure $E_CONNECT
    assert_output --partial 'External Account Binding'
}

@test "[ ACME ] Set EAB credentials" {
    run v-change-sys-acme-ca $ca EAB_KID "$PEBBLE_EAB_KID"
    assert_success
    run v-change-sys-acme-ca $ca EAB_HMAC_KEY "$PEBBLE_EAB_HMAC_KEY"
    assert_success
    run v-list-sys-acme-ca json
    assert_output --partial '"EAB_CONFIGURED": "yes"'
    refute_output --partial "$PEBBLE_EAB_HMAC_KEY"
}

@test "[ ACME ] Unknown CA is refused" {
    run v-add-acme-domain $user $domain '' '' ecdsa-256 does-not-exist
    assert_failure $E_NOTEXIST
}

@test "[ Web ] Request certificate from Pebble" {
    run v-add-acme-domain $user $domain "www.$domain" '' ecdsa-256 $ca
    assert_success
    refute_output

    run grep "DOMAIN='$domain'" $HESTIA/data/users/$user/web.conf
    assert_output --partial "ACME_CA='$ca'"
    assert_output --partial "LETSENCRYPT='yes'"
    assert_output --partial "SSL='yes'"
    # The web interface reads the CA from the listing
    run bash -c "v-list-web-domain $user $domain json | jq -r '.\"$domain\".ACME_CA'"
    assert_output "$ca"

    run openssl x509 -in $HESTIA/data/users/$user/ssl/$domain.crt -noout -issuer
    assert_output --partial 'Pebble'
    run openssl x509 -in $HESTIA/data/users/$user/ssl/$domain.crt -noout -ext subjectAltName
    assert_output --partial "www.$domain"
    assert_file_not_exist /var/log/hestia/LE-$user-$domain.log
}

@test "[ ACME ] Account is stored per CA" {
    run v-list-acme-user $user json
    assert_success
    assert_output --partial "\"$ca\""
    assert_file_exist $HESTIA/data/users/$user/ssl/acme/$ca/account.key
    assert_file_not_exist $HESTIA/data/users/$user/ssl/le.conf
}

@test "[ ACME ] Backup leaves out accounts bound to server EAB credentials" {
    source $HESTIA/func/acme.sh
    run grep -F "EAB='server'" $HESTIA/data/users/$user/ssl/acme/$ca/account.conf
    assert_success
    tmp=$(mktemp -d)
    cp -r $HESTIA/data/users/$user/ssl $tmp/
    acme_backup_strip_accounts $tmp/ssl
    assert_file_not_exist $tmp/ssl/acme/$ca/account.key
    assert_file_not_exist $tmp/ssl/acme/$ca/account.conf
    # Certificates are kept
    assert_file_exist $tmp/ssl/$domain.crt
    rm -rf $tmp
}

@test "[ ACME ] Pebble as server default" {
    run v-change-sys-acme-default-ca $ca
    assert_success
    run v-list-sys-acme-ca json
    assert_output --partial '"DEFAULT": "yes"'
}

@test "[ Web ] v-add-letsencrypt-domain uses the default CA" {
    run v-add-web-domain $user "le.$domain" $ip yes
    assert_success
    run v-add-letsencrypt-domain $user "le.$domain"
    assert_success
    refute_output
    run grep "DOMAIN='le.$domain'" $HESTIA/data/users/$user/web.conf
    assert_output --partial "ACME_CA='$ca'"
    run openssl x509 -in $HESTIA/data/users/$user/ssl/le.$domain.crt -noout -issuer
    assert_output --partial 'Pebble'
}

@test "[ ACME ] v-list-acme-user filters by CA" {
    run v-list-acme-user $user json $ca
    assert_success
    assert_output --partial "\"$ca\""
    assert_output --partial '"THUMB": "'
    refute_output --partial '"KID": ""'
    run v-list-acme-user $user json does-not-exist
    assert_failure $E_NOTEXIST
}

@test "[ ACME ] v-list-letsencrypt-user (deprecated) keeps the 1.10 output" {
    run bash -c "v-list-letsencrypt-user $user json $ca | jq -r '.\"$user\" | keys | join(\",\")'"
    assert_success
    assert_output 'EMAIL,EXPONENT,KID,MODULUS,THUMB'
    # Same thumbprint as v-list-acme-user
    thumb=$(v-list-acme-user $user json $ca | jq -r ".\"$user\".\"$ca\".THUMB")
    run bash -c "v-list-letsencrypt-user $user json $ca | jq -r '.\"$user\".THUMB'"
    assert_output "$thumb"
    run v-list-letsencrypt-user $user csv $ca
    assert_line --index 0 'USER,EMAIL,EXPONENT,MODULUS,THUMB,KID'
}

@test "[ ACME ] Let's Encrypt as server default again" {
    run v-change-sys-acme-default-ca letsencrypt
    assert_success
}

@test "[ Web ] Renew certificate (ARI replaces)" {
    serial=$(openssl x509 -in $HESTIA/data/users/$user/ssl/$domain.crt -noout -serial)
    run v-add-acme-domain $user $domain "www.$domain"
    assert_success
    refute_output
    run openssl x509 -in $HESTIA/data/users/$user/ssl/$domain.crt -noout -serial
    refute_output "$serial"
}

@test "[ Web ] Renewal run keeps a fresh certificate" {
    serial=$(openssl x509 -in $HESTIA/data/users/$user/ssl/$domain.crt -noout -serial)
    run v-update-letsencrypt-ssl
    assert_success
    run openssl x509 -in $HESTIA/data/users/$user/ssl/$domain.crt -noout -serial
    assert_output "$serial"
}

@test "[ ACME ] A CA missing on this server falls back to the default" {
    source $HESTIA/func/acme.sh
    run acme_usable_ca $user does-not-exist
    assert_output "$(acme_default_ca)"
    run acme_usable_ca $user $ca
    assert_output "$ca"
}

@test "[ Web ] Renewal moves a domain whose CA is gone to the default CA" {
    run v-change-sys-acme-default-ca $ca
    assert_success
    # As after restoring a backup from a server that had another CA
    sed -i "/^DOMAIN='le.$domain'/s/ACME_CA='[^']*'/ACME_CA='gone-ca'/" $HESTIA/data/users/$user/web.conf
    # An unreadable certificate is due for renewal
    echo broken > $HESTIA/data/users/$user/ssl/le.$domain.crt
    run v-update-letsencrypt-ssl
    assert_success
    run grep "DOMAIN='le.$domain'" $HESTIA/data/users/$user/web.conf
    assert_output --partial "ACME_CA='$ca'"
    run openssl x509 -in $HESTIA/data/users/$user/ssl/le.$domain.crt -noout -issuer
    assert_output --partial 'Pebble'
    # The user and the admin are told in the panel
    run v-list-user-notifications $user json
    assert_output --partial 'gone-ca'
    run v-list-user-notifications $ROOT_USER json
    assert_output --partial "SSL certificate authority missing ($user)"
    run v-change-sys-acme-default-ca letsencrypt
    assert_success
}

@test "[ Mail ] Request certificate for mail domain" {
    run v-add-mail-domain $user $domain
    assert_success
    run v-add-acme-domain $user $domain '' yes ecdsa-256 $ca
    assert_success
    refute_output
    run grep "DOMAIN='$domain'" $HESTIA/data/users/$user/mail.conf
    assert_output --partial "ACME_CA='$ca'"
}

@test "[ DNS ] Wildcard certificate with DNS-01 adds CAA record" {
    run v-change-sys-acme-ca $ca CAA 'pebble.test'
    assert_success
    run v-add-dns-domain $user $zone $ip
    assert_success
    run v-add-dns-record $user $zone '@' CAA '0 issue "letsencrypt.org"'
    assert_success
    run v-add-web-domain $user $zone $ip yes "*.$zone"
    assert_success

    run v-add-acme-domain $user $zone "*.$zone" '' ecdsa-256 $ca
    assert_success

    run v-list-dns-records $user $zone plain
    # The existing record stays, one for the CA is added
    assert_output --partial 'issue "letsencrypt.org"'
    assert_output --partial 'issue "pebble.test"'
}

@test "[ DNS ] Aliases covered by a wildcard alias are left out of the order" {
    run v-add-web-domain-alias $user $zone "www.$zone"
    assert_success

    run v-add-acme-domain $user $zone "www.$zone,*.$zone" '' ecdsa-256 $ca
    assert_success
    run openssl x509 -in $HESTIA/data/users/$user/ssl/$zone.crt -noout -ext subjectAltName
    assert_output --partial "*.$zone"
    refute_output --partial "www.$zone"

    run v-delete-web-domain-alias $user $zone "www.$zone"
    assert_success
}

@test "[ ACME ] Reject invalid pre-validation record" {
    run v-change-sys-acme-ca $ca DCV_TYPE A
    assert_failure $E_INVALID
    run v-change-sys-acme-ca $ca DCV_NAME 'bad name'
    assert_failure $E_INVALID
    run v-change-sys-acme-ca $ca DCV_VALUE 'not a domain!'
    assert_failure $E_INVALID
    # CNAME can't be at the apex
    run v-change-sys-acme-ca $ca DCV_NAME '@'
    assert_failure $E_INVALID
}

@test "[ DNS ] Pre-validation record is added once and kept" {
    run v-change-sys-acme-ca $ca DCV_VALUE 4b121cd89407a55a7b26e377ca2dd92f.pebble.test
    assert_success
    run v-list-sys-acme-ca json
    assert_output --partial '"DCV_NAME": "_dnsauth"'

    run v-add-acme-domain $user $zone "*.$zone" '' ecdsa-256 $ca
    assert_success
    run v-add-acme-domain $user $zone "*.$zone" '' ecdsa-256 $ca
    assert_success

    run bash -c "v-list-dns-records $user $zone plain | grep -c '_dnsauth'"
    assert_output '1'
    run v-list-dns-records $user $zone plain
    assert_output --partial '4b121cd89407a55a7b26e377ca2dd92f.pebble.test.'

    run v-change-sys-acme-ca $ca DCV_VALUE ''
    assert_success
}

@test "[ DNS ] Pre-validation TXT record at the apex keeps other TXT records" {
    run v-change-sys-acme-ca $ca DCV_TYPE TXT
    assert_success
    run v-change-sys-acme-ca $ca DCV_NAME '@'
    assert_success
    run v-change-sys-acme-ca $ca DCV_VALUE 'pebble-domain-verification=0123abcd'
    assert_success
    run v-add-dns-record $user $zone '@' TXT 'v=spf1 -all'
    assert_success

    run v-add-acme-domain $user $zone "*.$zone" '' ecdsa-256 $ca
    assert_success
    run v-add-acme-domain $user $zone "*.$zone" '' ecdsa-256 $ca
    assert_success

    run bash -c "v-list-dns-records $user $zone plain | grep -c 'pebble-domain-verification=0123abcd'"
    assert_output '1'
    run v-list-dns-records $user $zone plain
    assert_output --partial 'v=spf1 -all'

    run v-change-sys-acme-ca $ca DCV_VALUE ''
    assert_success
    run v-change-sys-acme-ca $ca DCV_NAME ''
    assert_success
    run v-change-sys-acme-ca $ca DCV_TYPE CNAME
    assert_success
}

@test "[ ACME ] Limit CA to users" {
    run v-change-sys-acme-ca $ca USERS does-not-exist-x
    assert_failure $E_NOTEXIST
    run v-change-sys-acme-ca $ca USERS "$user, $user"
    assert_success
    run bash -c "v-list-sys-acme-ca json | jq -r '.\"$ca\".USERS'"
    assert_output "$user"
    run bash -c "v-list-sys-acme-ca json $user | jq -r '.\"$ca\".ALLOWED'"
    assert_output 'yes'
    run bash -c "v-list-sys-acme-ca json $ROOT_USER | jq -r '.\"$ca\".ALLOWED'"
    assert_output 'no'
    run v-add-acme-user $ROOT_USER $ca
    assert_failure $E_FORBIDEN
    # Renewals of users who may not use the CA go to the default CA
    source $HESTIA/func/acme.sh
    run acme_usable_ca $ROOT_USER $ca
    assert_output "$(acme_default_ca)"
    run v-change-sys-acme-default-ca $ca
    assert_failure $E_INVALID
}

@test "[ ACME ] Default CA can't be limited to users" {
    run v-change-sys-acme-ca letsencrypt USERS $user
    assert_failure $E_INVALID
}

@test "[ ACME ] Own EAB credentials of a user" {
    run v-change-sys-acme-ca $ca EAB_KID ''
    assert_success
    run v-change-sys-acme-ca $ca EAB_HMAC_KEY ''
    assert_success
    run v-change-sys-acme-ca $ca USER_EAB yes
    assert_success
    run bash -c "v-list-sys-acme-ca json $user | jq -r '.\"$ca\".READY'"
    assert_output 'no'

    # Refused credentials are not stored and the old account stays
    key=$HESTIA/data/users/$user/ssl/acme/$ca/account.key
    old_key=$(sha256sum < $key)
    run v-add-acme-user $user $ca kid-unknown c2VjcmV0
    assert_failure $E_CONNECT
    assert_file_not_exist $HESTIA/data/users/$user/ssl/acme/$ca/eab.conf
    assert_equal "$(sha256sum < $key)" "$old_key"

    # HMAC key in a temporary file, as the web interface passes it
    hmac_file=$(mktemp /tmp/vstXXXXXXXX)
    echo "$PEBBLE_EAB_HMAC_KEY" > $hmac_file
    run v-add-acme-user $user $ca "$PEBBLE_EAB_KID" $hmac_file
    rm -f $hmac_file
    assert_success
    assert_file_exist $HESTIA/data/users/$user/ssl/acme/$ca/eab.conf
    run grep -F -- "$PEBBLE_EAB_HMAC_KEY" $HESTIA/log/system.log
    assert_failure
    # An account with the user's own EAB credentials is kept in backups
    run grep -F "EAB='user'" $HESTIA/data/users/$user/ssl/acme/$ca/account.conf
    assert_success
    source $HESTIA/func/acme.sh
    tmp=$(mktemp -d)
    cp -r $HESTIA/data/users/$user/ssl $tmp/
    acme_backup_strip_accounts $tmp/ssl
    assert_file_exist $tmp/ssl/acme/$ca/account.key
    rm -rf $tmp
    run bash -c "v-list-sys-acme-ca json $user | jq -r '.\"$ca\" | .READY + \" \" + .USER_EAB_KID'"
    assert_output "yes $PEBBLE_EAB_KID"
    run v-list-sys-acme-ca json $user
    refute_output --partial "$PEBBLE_EAB_HMAC_KEY"

    run v-add-acme-domain $user $domain "www.$domain" '' ecdsa-256 $ca
    assert_success
}

@test "[ DNS ] Pre-validation value of a user's own account" {
    run v-change-sys-acme-ca $ca DCV_VALUE 4b121cd89407a55a7b26e377ca2dd92f.pebble.test
    assert_success
    run v-change-acme-user-dcv $user $ca 'not a domain!'
    assert_failure $E_INVALID
    run v-change-acme-user-dcv $user $ca 9c0e4a1b2d3f4e5a6b7c8d9e0f1a2b3c.pebble.test.
    assert_success
    run bash -c "v-list-sys-acme-ca json $user | jq -r '.\"$ca\" | .DCV_VALUE + \" \" + .USER_DCV_VALUE'"
    assert_output '4b121cd89407a55a7b26e377ca2dd92f.pebble.test 9c0e4a1b2d3f4e5a6b7c8d9e0f1a2b3c.pebble.test'

    # The user's value is added instead of the server wide one. A CNAME has
    # one value: remove the record of the server account from earlier tests.
    for id in $(v-list-dns-records $user $zone json | jq -r '.[] | select(.RECORD == "_dnsauth") | .ID'); do
        v-delete-dns-record $user $zone $id
    done
    run v-add-acme-domain $user $zone "*.$zone" '' ecdsa-256 $ca
    assert_success
    run v-list-dns-records $user $zone plain
    assert_output --partial '9c0e4a1b2d3f4e5a6b7c8d9e0f1a2b3c.pebble.test.'
    refute_output --partial '4b121cd89407a55a7b26e377ca2dd92f.pebble.test.'

    run v-change-acme-user-dcv $user $ca ''
    assert_success
    assert_file_not_exist $HESTIA/data/users/$user/ssl/acme/$ca/dcv.conf
    run v-change-sys-acme-ca $ca DCV_VALUE ''
    assert_success
}

@test "[ ACME ] Open CA to every user again" {
    run v-change-sys-acme-ca $ca USERS ''
    assert_success
    run v-change-sys-acme-ca $ca USER_EAB no
    assert_success
    run v-change-sys-acme-ca $ca EAB_KID "$PEBBLE_EAB_KID"
    assert_success
    run v-change-sys-acme-ca $ca EAB_HMAC_KEY "$PEBBLE_EAB_HMAC_KEY"
    assert_success
    # The HMAC key is never logged
    run grep -F -- "$PEBBLE_EAB_HMAC_KEY" $HESTIA/log/system.log
    assert_failure
}

@test "[ ACME ] Remove own EAB credentials of a user" {
    dir=$HESTIA/data/users/$user/ssl/acme/$ca
    run v-delete-acme-user $user $ca
    assert_success
    assert_file_not_exist $dir/eab.conf
    assert_file_not_exist $dir/account.key
    run v-delete-acme-user $user $ca
    assert_failure $E_NOTEXIST
    # The pre-validation value belongs to the user's own account
    run v-change-acme-user-dcv $user $ca 9c0e4a1b2d3f4e5a6b7c8d9e0f1a2b3c.pebble.test
    assert_failure $E_NOTEXIST

    # A new account is registered with the server wide credentials
    run v-add-acme-user $user $ca
    assert_success
    run grep -F "EAB='server'" $dir/account.conf
    assert_success
    run bash -c "v-list-sys-acme-ca json $user | jq -r '.\"$ca\".USER_EAB_KID'"
    assert_output ''
}

@test "[ ACME ] CA in use can't be deleted" {
    run v-delete-sys-acme-ca $ca
    assert_failure $E_INUSE
}

@test "[ Web ] Delete certificates" {
    run v-delete-letsencrypt-domain $user $domain yes
    assert_success
    run grep "DOMAIN='$domain'" $HESTIA/data/users/$user/web.conf
    assert_output --partial "ACME_CA=''"
    run v-delete-letsencrypt-domain $user $domain yes yes
    assert_success
    run v-delete-letsencrypt-domain $user $zone yes
    assert_success
    run v-delete-letsencrypt-domain $user "le.$domain" yes
    assert_success
}

@test "[ ACME ] Account of Hestia 1.10 is reused" {
    ssl=$HESTIA/data/users/$user/ssl
    rm -rf $ssl/acme/letsencrypt
    openssl genrsa -out $ssl/user.key 2048 2> /dev/null
    printf "EMAIL='$user@hestiacp.com'\nKID='https://acme-v02.api.letsencrypt.org/acme/acct/1234'\n" > $ssl/le.conf
    run v-list-acme-user $user json letsencrypt
    assert_success
    assert_output --partial 'acct/1234'
    assert_file_exist $ssl/acme/letsencrypt/account.key
    # The old files stay for a downgrade
    assert_file_exist $ssl/le.conf
}

@test "[ ACME ] Delete Pebble CA" {
    run v-delete-sys-acme-ca $ca
    assert_success
    assert_dir_not_exist $HESTIA/data/users/$user/ssl/acme/$ca
    run v-delete-sys-acme-ca letsencrypt
    assert_failure $E_FORBIDEN
}

@test "Delete user" {
    run v-change-sys-acme-ca google USERS $user
    assert_success
    run v-delete-user $user
    assert_success
    # The CA isn't opened to every user when its last user is deleted
    run bash -c "v-list-sys-acme-ca json | jq -r '.google | .USERS + \" \" + .ENABLED'"
    assert_output '- no'
    run v-change-sys-acme-ca google USERS ''
    assert_success
    # /etc/hosts can be a bind mount (containers): rewrite it in place
    grep -v '# hestia-acme-test$' /etc/hosts > /tmp/hestia-acme-hosts
    cat /tmp/hestia-acme-hosts > /etc/hosts
    rm -f /tmp/hestia-acme-env.sh /tmp/hestia-acme-hosts
}
