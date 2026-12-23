# SSL Certificates

## How to setup Let’s Encrypt for the control panel

Make sure the hostname of the server is pointed to the server’s IP address and that you set the hostname correctly.

Running the following commands will change the hostname and generate a Let’s Encrypt certificate for the control panel:

```bash
v-change-sys-hostname host.domain.tld
v-add-letsencrypt-host
```

## Using another certificate authority (ACME)

Besides Let’s Encrypt, Hestia can get certificates from any certificate authority (CA) that supports the ACME protocol, such as ZeroSSL, Google Trust Services, SSL.com or an internal CA like step-ca. `v-add-letsencrypt-domain` and `v-add-acme-domain` are the same command: they take an optional CA id as the last argument, and use the server default CA (Let’s Encrypt unless you change it) when none is given.

The available CAs are listed with:

```bash
v-list-sys-acme-ca
```

Hestia ships with presets for `letsencrypt`, `zerossl` and `google`. In the web interface, they are managed under **Server Settings** → **Configure** → **SSL** → **ACME Certificate Authorities**. When more than one CA is enabled there, users can pick one per web or mail domain.

### Free certificate authorities known to work

These CAs issue free certificates and have been tested with Hestia:

| CA                    | Hestia id     | Directory URL                                    | CAA domain        | EAB credentials                                                                      |
| --------------------- | ------------- | ------------------------------------------------ | ----------------- | ------------------------------------------------------------------------------------ |
| Let’s Encrypt         | `letsencrypt` | `https://acme-v02.api.letsencrypt.org/directory` | `letsencrypt.org` | Not needed                                                                           |
| ZeroSSL               | `zerossl`     | `https://acme.zerossl.com/v2/DV90`               | `sectigo.com`     | Requested automatically with the user’s email address, or from the ZeroSSL dashboard |
| Google Trust Services | `google`      | `https://dv.acme-v02.api.pki.goog/directory`     | `pki.goog`        | From a Google Cloud project: `gcloud publicca external-account-keys create`          |
| SSL.com               | add it        | `https://acme.ssl.com/sslcom-dv-ecc`             | `ssl.com`         | From your SSL.com account                                                            |
| Actalis               | add it        | `https://acme-api.actalis.com/acme/directory`    | `actalis.it`      | From your Actalis account                                                            |

The first three are presets: set the EAB credentials when needed (see [External Account Binding](#external-account-binding-eab)) and enable them. Add SSL.com and Actalis first:

```bash
v-add-sys-acme-ca sslcom SSL.com https://acme.ssl.com/sslcom-dv-ecc ssl.com yes
v-add-sys-acme-ca actalis Actalis https://acme-api.actalis.com/acme/directory actalis.it yes
```

SSL.com has a separate directory for RSA keys, `https://acme.ssl.com/sslcom-dv-rsa`. The free plans differ per CA, for example in wildcard support and the number of names in one certificate: check the CA’s terms. A request outside the plan is refused by the CA with an error that names the problem.

### External Account Binding (EAB)

ZeroSSL, Google Trust Services and most commercial CAs require External Account Binding: a key id and an HMAC key from your account at the CA. Set them once for the server:

```bash
v-change-sys-acme-ca google EAB_KID <key id>
v-change-sys-acme-ca google EAB_HMAC_KEY <hmac key>
v-change-sys-acme-ca google ENABLED yes
```

For ZeroSSL, Hestia requests EAB credentials automatically with the email address of the user when none are set. A user can also have their own credentials:

```bash
v-add-acme-user bob google <key id> <hmac key>
```

To let users enter their own credentials in the web interface, under **Edit User** → **SSL Certificate Authorities**, turn on **Users can enter their own EAB credentials** for the CA, or:

```bash
v-change-sys-acme-ca google USER_EAB yes
```

Hestia registers a new account at the CA with the credentials when they are saved, and keeps them only if the CA accepts them. Until a user has entered credentials, the CA is not offered to them unless server wide credentials are set.

To remove a user's own credentials, and the account registered with them, empty both fields in the web interface, or:

```bash
v-delete-acme-user bob google
```

Certificates already issued are kept. The next certificate from the CA is requested with the server wide credentials; without those the CA is no longer offered to the user, and domains on it are renewed at the server default CA.

### Limiting a CA to some users

A CA, and the server wide EAB credentials set for it, can be limited to some users. Other users can't pick it, and `v-add-acme-domain` and `v-add-acme-user` refuse it for them:

```bash
v-change-sys-acme-ca google USERS 'bob,alice'
v-change-sys-acme-ca google USERS '' # every user again
```

In the web interface, this is the **Allowed Users** field of the CA. The default CA can't be limited, and a limited CA can't become the default. When the last user of the list is deleted, the CA is disabled and its list set to `-` (no user), so a new user with the same name does not get access. Certificates of a user who is taken off the list are renewed at the server default CA from then on, see below.

### Backups and moving to another server

A user backup holds the user's ACME accounts and their own EAB credentials, but not the CA list of the server (custom CAs, server wide EAB credentials, `USERS`). Accounts registered with the server wide EAB credentials of a CA are left out too: with the account key, certificates could be ordered on the server's account outside of Hestia. After a restore, a new account is registered when the next certificate is requested. When a backup is restored, a web or mail domain whose CA does not exist on the new server, or that the user can't use there, is moved to the server default CA; the restore log says which. The restored certificate is kept until it is due for renewal.

The renewal run does the same for any domain whose CA has become unavailable to its user, and emails the admin the list of domains it moved. In both cases the user and the admin get a panel notification naming the missing CA. To move a domain back, add the CA (or allow the user) and pick it again in the domain settings.

### Requesting a certificate

```bash
v-add-acme-domain admin example.com www.example.com '' ecdsa-256 zerossl
v-add-acme-domain admin example.com '' yes ecdsa-256 zerossl # mail domain
```

The domain remembers its CA (`ACME_CA` in `web.conf` or `mail.conf`), so renewals use the same CA. Certificates issued before Hestia 1.11 have no CA stored and keep being renewed at Let’s Encrypt. To change the CA used when none is given:

```bash
v-change-sys-acme-default-ca zerossl
```

Existing certificates keep their CA. Choose another CA in the domain settings, or pass it to `v-add-letsencrypt-domain`, to move a domain.

### Internal CAs

Add your own CA with its ACME directory URL. For a CA that is not publicly trusted, give the path to its root certificate so Hestia can verify the connection:

```bash
v-add-sys-acme-ca step-ca 'Internal CA' https://ca.example.lan/acme/acme/directory '' no /etc/ssl/internal-root.pem
```

The fourth argument is the CAA domain: the domain that identifies the CA in DNS CAA records ([RFC 8659](https://www.rfc-editor.org/rfc/rfc8659)), for example `letsencrypt.org`, `sectigo.com` for ZeroSSL, `pki.goog` for Google Trust Services or `digicert.com` for DigiCert and GeoTrust. CAA records say which CAs may issue certificates for a domain. When Hestia hosts the DNS zone of a domain, it adds `CAA 0 issue "<caa domain>"` before requesting a certificate, unless the zone already allows the CA, and `0 issuewild` for wildcard certificates when the zone limits wildcards. Existing CAA records are never removed. Change it later in the settings of the CA in the web interface, or with `v-change-sys-acme-ca ID CAA <domain>`.

Use the exact value from the CA’s documentation. A wrong value is worse than none: on a zone without CAA records, Hestia would add a record that allows only that value, and the CA itself would then refuse to issue. Leave it empty if unsure; Hestia then doesn’t touch CAA records.

The CAA domain is not a validation record. CAs that check a DNS record before issuing (such as a `_dnsauth` CNAME) are set up with `DCV_NAME`, `DCV_TYPE` and `DCV_VALUE`, see [Domain validation in advance](#domain-validation-in-advance). The ACME `dns-persist-01` challenge also names the CA by this issuer domain, in a TXT record at `_validation-persist.<domain>`, see [Persistent validation](#persistent-validation-dns-persist-01).

### Domain validation in advance

Some CAs validate your domains outside ACME: their dashboard shows a DNS record, such as a `_dnsauth` CNAME, that has the same value for every domain of your account. Once the CA has seen the record, it issues certificates without an HTTP or DNS challenge. Set the record for the CA:

```bash
v-change-sys-acme-ca myca DCV_VALUE 4b121cd89407a55a7b26e377ca2dd92f.example-ca.eu
v-change-sys-acme-ca myca DCV_NAME _dnsauth # default
v-change-sys-acme-ca myca DCV_TYPE CNAME    # or TXT
```

The record name and type differ per CA: check the CA's instructions. For a TXT record at the zone apex, set the type first and use `@` as the name:

```bash
v-change-sys-acme-ca myca DCV_TYPE TXT
v-change-sys-acme-ca myca DCV_NAME @
v-change-sys-acme-ca myca DCV_VALUE example-ca-domain-verification=0123abcd
```

Existing TXT records at the same name, such as SPF, are kept. CAs that give every domain its own record name or value are not supported: add those records yourself.

When Hestia hosts the DNS zone of a domain, it adds the record before requesting a certificate. The record is never removed, because the CA checks it again later. For zones hosted elsewhere, add the record yourself; the domain settings show it when the CA is selected. The CA can take some time to check a new record, so the first request may fail: try again later.

The record belongs to the server wide account of the CA. Users with their own EAB credentials (`v-add-acme-user`) have their own account at the CA, with a different value. They enter it under **Edit User** → **SSL Certificate Authorities**, or:

```bash
v-change-acme-user-dcv bob myca 9c0e4a1b2d3f4e5a6b7c8d9e0f1a2b3c.example-ca.eu
```

The record name and type stay those of the CA. The value is used for the user's domains instead of the server wide one, and is removed with the user's EAB credentials (`v-delete-acme-user`). An empty value goes back to the server wide one.

### Persistent validation (dns-persist-01)

Some CAs, such as Actalis, can validate a domain with a TXT record that is published once and stays valid for later certificates and renewals: `_validation-persist.<domain>`, naming the CA and your ACME account ([draft-ietf-acme-dns-persist](https://datatracker.ietf.org/doc/draft-ietf-acme-dns-persist/)). Turn it on per CA with **Use persistent DNS validation** in the CA settings, or:

```bash
v-add-sys-acme-ca actalis Actalis https://acme-api.actalis.com/acme/directory actalis.it yes
v-change-sys-acme-ca actalis EAB_KID <key id>
v-change-sys-acme-ca actalis EAB_HMAC_KEY <hmac key>
v-change-sys-acme-ca actalis DNS_PERSIST yes
```

For each domain and alias of a certificate:

- When the DNS zone is hosted on this server, Hestia adds the record and keeps it. It is not removed when the certificate is deleted; delete the record to revoke the validation.
- For a zone hosted elsewhere, Hestia uses the record once it is published. Until then it uses the usual HTTP validation and the error message or the log (`/var/log/hestia/LE-<user>-<domain>.log`) shows the record to add.

The value is tied to the ACME account (and in recent versions of the draft also to the domain and the account key). New EAB credentials or a new account key need new records: Hestia adds them to hosted zones, records elsewhere must be updated by hand. The record format changed between versions of the draft; Hestia recognizes the version the CA uses from its directory and challenge.

### Renewal

Certificates are renewed when the CA’s ACME Renewal Information (ARI, RFC 9773) says so, or otherwise when less than a third of their lifetime is left (30 days for a 90 day certificate). This also works for the shorter certificate lifetimes Let’s Encrypt is moving to.

A failed renewal is retried on every daily run while the certificate is still valid, and once a week for 90 days after it expired. The admin gets an email for the first failure of a certificate, and for every failure once it has a week or less left.

### Testing with the Let’s Encrypt staging environment

To test without hitting the rate limits of Let’s Encrypt, add its staging environment and make it the default. Staging certificates are not trusted by browsers, so only do this on test servers:

```bash
v-add-sys-acme-ca letsencrypt-staging 'LE staging' https://acme-staging-v02.api.letsencrypt.org/directory letsencrypt.org no
v-change-sys-acme-default-ca letsencrypt-staging
```

Certificates from a CA whose id contains `staging` are renewed on every run of `v-update-letsencrypt-ssl`, to make renewals easy to test. Switch back with `v-change-sys-acme-default-ca letsencrypt`.

### Preferred chain

Some CAs offer more than one certificate chain. To use the chain that ends at a specific root, set its common name:

```bash
v-change-sys-acme-ca letsencrypt PREFERRED_CHAIN 'ISRG Root X1'
```

## Common errors using Let’s Encrypt

::: info
Due to changes in the code, the error message has been changed. The following list will be extended in the future.
:::

| Error         | Message                                                                                                                                                                                                              |
| ------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `rateLimited` | The rate limit of the maximum requests have been passed. Please check [https://crt.sh](https://crt.sh) or [CertObserver CT search](https://certobserver.com/ct-search) to see how many active certificates you have. |

### Let’s Encrypt domain verification failed

When requesting an SSL certificate, you may encounter the following error:

```bash
Error: Let’s Encrypt domain verification failed (example.com). Details: unauthorized: ...
```

This could mean multiple things:

1. Cloudflare’s proxy is enabled and the **SSL/TLS** setting is set to **Full (strict)**.
2. Nginx or Apache is not reloading correctly.
3. IPv6 is setup. Disable IPv6 in DNS.
4. There is an issue with a template.

In the future we hope to improve debugging, but currently the easiest way to debug this issue is to navigate to `/var/log/hestia/` and inspect the desired log file (`LE-{user}-{domain}.log`), which should appear after requesting a certificate.

The log has one section per step of the ACME protocol:

| Step   | What happens                                         |
| ------ | ---------------------------------------------------- |
| Step 1 | A new order is placed for the domain and its aliases |
| Step 2 | The authorization of each domain name is fetched     |
| Step 3 | The CA is asked to validate the challenge            |
| Step 4 | Hestia waits for the validation result               |
| Step 5 | The certificate request (CSR) is sent                |
| Step 6 | Hestia waits until the certificate is issued         |
| Step 7 | The certificate is downloaded                        |

When validation fails, the answer in **Step 4** contains a `challenges` list with an `error` that explains what the CA saw, for example a wrong HTTP status or a DNS error. The error is also shown in the message of the failed command.

### Other tips for debugging Let’s Encrypt

Try to use [Let’s Debug](https://letsdebug.net):

1. Enter your domain name.
2. Make sure HTTP-01 is selected
3. Run the test

Once the test is completed, it will show an error or a success message, containing more information.

## Can I enable Cloudflare’s proxy with Let’s Encrypt?

Yes, you are able to use Let’s Encrypt certificates with Cloudflare’s proxy, however you need to follow some special steps:

1. Disable Cloudflare’s proxy for the desired domain.
2. Wait at least 5 minutes, for DNS caches to expire.
3. Request the certificate via the control panel or use the CLI command.
4. Re-enable the proxy.
5. In the **SSL/TLS** tab, switch over to **Full (strict)**.

## Can I use a Cloudflare Origin CA SSL Certificate?

1. Create an Origin CA certificate by [following these steps](https://developers.cloudflare.com/ssl/origin-configuration/origin-ca#1-create-an-origin-ca-certificate).
2. Once generated, enter your SSL keys in the **Edit Web Domain** page.
3. In the **SSL Certificate Authority / Intermediate** box, enter [this certificate](https://developers.cloudflare.com/ssl/static/origin_ca_rsa_root.pem).
4. In Cloudflare’s **SSL/TLS** tab, switch over to **Full (strict)**.
