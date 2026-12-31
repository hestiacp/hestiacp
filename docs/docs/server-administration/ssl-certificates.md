# SSL Certificates

## How to setup Let’s Encrypt for the control panel

Make sure the hostname of the server is pointed to the server’s IP address and that you set the hostname correctly.

Running the following commands will change the hostname and generate a Let’s Encrypt certificate for the control panel:

```bash
v-change-sys-hostname host.domain.tld
v-add-letsencrypt-host
```

## Let’s Encrypt DNS validation with Cloudflare

By default Let’s Encrypt checks that you control a domain by fetching a file from your web server (HTTP validation). That fails when the server can’t be reached from the internet, for example on a private network or behind a VPN, and it can’t be used for wildcard certificates. If the DNS of the domain is hosted at Cloudflare, Hestia can publish the check as a temporary DNS record through the Cloudflare API instead (DNS validation). The server then only needs outgoing access to Let’s Encrypt and Cloudflare. Renewals use the same method automatically.

1. In the Cloudflare dashboard, go to **My Profile** → **API Tokens** → **Create Token** and create a custom token with the permissions **Zone** → **Zone** → **Read** and **Zone** → **DNS** → **Edit**. Limit **Zone Resources** to the zones you use with Hestia.
2. Save the token in Hestia:
   - for your own account: **Edit User** → **Cloudflare API token for Let’s Encrypt DNS validation**, or `v-add-letsencrypt-dns-api USER cloudflare`;
   - for the whole server (administrators): **Server Settings** → **SSL** → **Let’s Encrypt DNS validation**, or `v-add-sys-letsencrypt-dns-api cloudflare`.
3. In **Edit Web Domain** or **Edit Mail Domain**, enable **Use Let’s Encrypt to obtain SSL certificate** and choose **Validation: DNS through the Cloudflare API**. From the CLI:

```bash
v-add-letsencrypt-domain user example.com www.example.com '' '' cloudflare
# Wildcard certificate: add the *.example.com alias to the web domain first
v-add-letsencrypt-domain user example.com '*.example.com' '' '' cloudflare
```

Good to know:

- The commands read the token from standard input when it isn’t given as an argument (`echo "$TOKEN" | v-add-letsencrypt-dns-api user cloudflare`), so it doesn’t end up in the shell history.
- A user’s own token is used before the server token. Only administrators can use the server token, unless you allow all users in **Server Settings** (`v-change-sys-config-value LE_DNS_API_SHARED yes`). Only do that if you trust every user with all zones the token can edit.
- Tokens are stored readable by root only (`/usr/local/hestia/data/users/USER/dns-api.conf` and `/usr/local/hestia/conf/dns-api.conf`) and are checked against the Cloudflare API before they are saved. They are never shown again and are not included in backups: after restoring a user on another server, save the token again.
- Hestia only adds and removes its own `_acme-challenge` TXT records (marked with the comment “Hestia ACME challenge”). It doesn’t change other records. If the zone has a CAA record, it must allow `letsencrypt.org`.
- Cloudflare’s proxy (orange cloud) can stay on with DNS validation.

## Common errors using Let’s Encrypt

::: info
Due to changes in the code, the error message has been changed. The following list will be extended in the future.
:::

| Error         | Message                                                                                                                                                                                                              |
| ------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `rateLimited` | The rate limit of the maximum requests have been passed. Please check [https://crt.sh](https://crt.sh) or [CertObserver CT search](https://certobserver.com/ct-search) to see how many active certificates you have. |

### Let’s Encrypt validation status 400

When requesting an SSL certificate, you may encounter the following error:

```bash
Error: Let’s Encrypt validation status 400. Details: Unable to update challenge :: authorisation must be pending
```

This could mean multiple things:

1. Cloudflare’s proxy is enabled and the **SSL/TLS** setting is set to **Full (strict)**.
2. Nginx or Apache is not reloading correctly.
3. IPv6 is setup. Disable IPv6 in DNS.
4. There is an issue with a template.

In the future we hope to improve debugging, but currently the easiest way to debug this issue is to navigate to `/var/log/hestia/` and inspect the desired log file (`LE-{user}-{domain}.log`), which should appear after requesting a certificate.

Find **Step 5**, where you will see something similar to the following:

```bash
==[Step 5]==
- status: 200
- nonce: 0004EDQMty6_ZOb1BdRQSc-debiHXGXaXbZuyySFU2xoogk
- validation: pending
- details:
- answer: HTTP/2 200
server: nginx
date: Wed, 21 Apr 2021 22:32:16 GMT
content-type: application/json
content-length: 186
boulder-requester: 80260362
cache-control: public, max-age=0, no-cache
link: <https://acme-v02.api.letsencrypt.org/directory>;rel="index"
link: <https://acme-v02.api.letsencrypt.org/acme/authz-v3/12520447717>;rel="up"
location: https://acme-v02.api.letsencrypt.org/acme/chall-v3/12520447717/scDRXA
replay-nonce: 0004EDQMty6_ZOb1BdRQSc-debiHXGXaXbZuyySFU2xoogk
x-frame-options: DENY
strict-transport-security: max-age=604800

{
  "type": "http-01",
  "status": "pending",
  "url": "https://acme-v02.api.letsencrypt.org/acme/chall-v3/12520447717/scDRXA",
  "token": "9yriok5bpLtV__m-rZ8f2tQmrfeQli0tCxSj4iNkv2Y"
}
```

By following the URL in the JSON response, you will get more info about what went wrong.

### Other tips for debugging Let’s Encrypt

Try to use [Let’s Debug](https://letsdebug.net):

1. Enter your domain name.
2. Make sure HTTP-01 is selected
3. Run the test

Once the test is completed, it will show an error or a success message, containing more information.

## Can I enable Cloudflare’s proxy with Let’s Encrypt?

Yes. With DNS validation (see Let’s Encrypt DNS validation with Cloudflare above) the proxy can stay enabled. With HTTP validation you need to follow some special steps:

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
