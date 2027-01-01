# Web Domains

To manage your web domains, navigate to the **Web <i class="fas fa-fw fa-globe-americas"></i>** tab.

## Adding a web domain

1. Click the **<i class="fas fa-fw fa-plus-circle"></i> Add Web Domain** button.
2. Enter the domain name in the **Domain** field.
   - If you wish to manage this domain’s DNS in Hestia, check the box labeled **Create DNS zone**
   - If you wish to enable mail for this domain, check the box labeled **Enable mail for this domain**.
3. Click the **<i class="fas fa-fw fa-save"></i> Save** button in the top right.

## Installing an app

1. Click the domain name or the <i class="fas fa-fw fa-pencil-alt"><span class="visually-hidden">edit</span></i> icon that appears on hover.
2. Click the **<i class="fas fa-fw fa-magic"></i> Quick install App** button in the top right.
3. Select the application you want to install and click the **Setup** button.
4. Fill out the fields. If the app uses a database, you will have the option to auto-create a database or use an existing one.
5. Click the **<i class="fas fa-fw fa-save"></i> Save** button in the top right.

::: warning
Depending on the application you chose to install, this can take 30 seconds or longer. Do not reload or close the tab!
:::

## Editing a web domain

1. Click the domain name or the <i class="fas fa-fw fa-pencil-alt"><span class="visually-hidden">edit</span></i> icon that appears on hover.
2. Make your changes. The options are explained below.
3. Click the **<i class="fas fa-fw fa-save"></i> Save** button in the top right.

## Viewing access and error logs

1. Hover over the domain whose logs you want to view.
2. Click the <i class="fas fa-fw fa-binoculars"><span class="visually-hidden">logs</span></i> icon.
3. At the top of the page, you have the possibility to download the logs or view the error logs instead.

## Suspending a web domain

1. Hover over the domain you want to suspend.
2. Click the <i class="fas fa-fw fa-pause"><span class="visually-hidden">suspend</span></i> icon on the right of the web domain.

## Deleting a web domain

1. Hover over the domain you want to delete.
2. Click the <i class="fas fa-fw fa-trash"><span class="visually-hidden">delete user</span></i> icon on the right of the web domain. **Both** the web domain and the linked FTP accounts will get deleted.

## Web domain configuration

### Enabling statistics

1. Chose **awstats** in the selection boxed labelled **Web Statistics**.
2. If desired, enter a username and password.
3. Click the **<i class="fas fa-fw fa-save"></i> Save** button in the top right.
4. Navigate to `https://domain.tld/vstats/` to view the stats.

### Managing redirections

1. Check the **Enable domain redirection** box.
2. Select the option you want. When selecting **Redirect visitors to a custom domain or web address** you have to option to select the HTTP status code (301 by default).

::: warning
If your domain is an [internationalized domain name (IDN)](https://en.wikipedia.org/wiki/Internationalized_domain_name) containing special characters, even if you select `www.domain.tld` or `domain.tld`, it will convert the domain to [punycode](https://en.wikipedia.org/wiki/Punycode) and select **Redirect visitors to a custom domain or web address**.
:::

### Enabling SSL

1. Check the **Enable SSL for this domain** box.
2. Check the **Use Let’s Encrypt to obtain SSL certificate** box to use Let’s Encrypt.
3. Depending on your requirements, you can enable **Enable automatic HTTPS redirection** or **Enable HTTP Strict Transport Security (HSTS)**.
4. Click the **<i class="fas fa-fw fa-save"></i> Save** button in the top right.

If you want to use your own SSL certificate you can enter the SSL certificate in the text area.

If you are having issues with enabling Let’s Encrypt, please refer to our [SSL certificates](../server-administration/ssl-certificates) documentation.

### Enabling HTTP/3

HTTP/3 makes pages load faster on mobile and lossy connections. To enable it, check **Enable HTTP/3 (QUIC)** under the SSL options and click **<i class="fas fa-fw fa-save"></i> Save**. It works with every template and needs SSL. HTTP/3 is served on the IPv4 and the IPv6 address of the domain.

HTTP/3 runs over UDP. When the Hestia firewall is enabled, UDP port 443 is opened automatically, in the IPv6 firewall too. If that rule is deleted, rebuilding a domain with HTTP/3 enabled adds it again. If there is another firewall in front of the server (for example at your hosting provider), allow UDP port 443 there as well, otherwise browsers fall back to HTTP/2 after a QUIC error.

When nginx supports HTTP/3, it listens on UDP port 443 on every IP address of the server, unless another service (a VPN for example) already uses that port. HTTP/3 can't be enabled in that case. Browsers only use HTTP/3 on domains that have it enabled.

If you wrote `nginx.ssl.conf_http3` for a domain yourself, Hestia keeps your file.

New installations no longer include the `wordpress-http3`, `wordpress-disable-xmlrpc-http3` and `wordpress_mu_subdir-http3` templates. Use the matching template without `-http3` and enable HTTP/3 instead. Servers that already have these templates keep them, but they are not updated anymore.

From the command line, use `v-add-web-domain-ssl-http3` and `v-delete-web-domain-ssl-http3`. Whether a web domain has HTTP/3 enabled is shown in the `SSL_HTTP3` field of `v-list-web-domain` and in the `HTTP3` column of `v-list-web-domains`. To enable HTTP/3 for webmail, see [Mail domains](./mail-domains#enabling-http-3-for-webmail).

::: info
HTTP/3 needs nginx with the `http_v3_module`. The nginx packages Hestia installs include it.
:::

### Changing PHP version

::: info
This option is not always available. It may be disabled in the server settings. Please contact your server administrator for more information.
:::

1. Select the desired PHP version in the **Backend Template** field.

### Using a different root directory

1. Check the **Custom document root** box.
2. Select the domain name where you want this domain to point.
3. Select the path. For example, `/public/` will link to `/home/user/web/domain.tld/public_html/public/`.

### Additional FTP accounts

1. Check the **Additional FTP accounts** box.
2. Enter a username and a password (or generate one). The username will be prefixed by `user_`.
3. Enter the path the account will be able to access.
4. Optionally, provide an email address where the login details will be sent.

To add another FTP account, click the **Add FTP account** button, then click the **<i class="fas fa-fw fa-save"></i> Save** button in the top right.

To delete an FTP account, click the **DELETE** link on the right of its name, then click the **<i class="fas fa-fw fa-save"></i> Save** button in the top right.

To change the password, update the password field, then click the **<i class="fas fa-fw fa-save"></i> Save** button in the top right.

### Proxy templates

::: info
Depending on the server setup, this option may not be available.
:::

- **default**: All purpose template. Suitable for most usecases.
- **caching**: Template with proxy cache enabled. Suitable for mostly static content, for example: blogs or news websites.
- **hosting**: Similar to default.

Any custom templates will also show up here.

::: tip
Any custom templates starting with `caching-` will allow the use of the **<i class="fas fa-fw fa-trash"></i> Purge Nginx Cache** button. Make sure a `.sh` file exists for `caching-my-template` with at least [this content](https://github.com/hestiacp/hestiacp/blob/main/install/deb/templates/web/nginx/caching.sh)
:::

### Web templates

For servers running Apache2 and Nginx, the **default** template will work fine.

For servers running Nginx only, pick the template matching the app name you are going to use.

### Managing Nginx caching

When Nginx caching is enabled (using FastCGI cache or with a caching-enabled template), you can purge the cache via the **<i class="fas fa-fw fa-trash"></i> Purge Nginx Cache** button.

When using Nginx only, you can enable FastCGI caching using the **Enable FastCGI Cache** box. When checked, an option is shown to determine for how long the cache is considered valid.

### Additional nginx and Apache directives

::: info
Only admins can see and change these fields. Users without admin rights keep the options of their templates.
:::

Add directives to a single domain without a custom template. They are kept when the domain is rebuilt or its template is changed.

1. Click the **<i class="fas fa-fw fa-cog"></i> Advanced Options** button.
2. Fill in the fields under **Additional directives**.
3. Click the **<i class="fas fa-fw fa-save"></i> Save** button in the top right.

Only the fields of the web servers that serve the domain are shown:

| Field                                              | Web server | Used for                                   |
| -------------------------------------------------- | ---------- | ------------------------------------------ |
| **Outside of the server block**                    | nginx      | `map`, `geo`, `limit_req_zone`, `upstream` |
| **Inside of the server block, for HTTP and HTTPS** | nginx      | `location`, `rewrite`, `if`, `add_header`  |
| **Inside of the VirtualHost, for HTTP and HTTPS**  | Apache2    | `RewriteRule`, `RewriteMap`, `Header`      |

The web servers test all fields together. If one of them has an error, none is changed and the error of the web server is shown.

From the command line, use `v-change-web-domain-directives` and `v-list-web-domain-directives`.

::: warning
Directives outside of the server block are loaded for the whole server. Only define maps, zones and upstreams there, and include the name of the domain in their names. Other directives, like `add_header`, would affect all domains.
:::

#### Example: redirects from a list

Outside of the server block:

```nginx
map $uri $example_com_redirect {
	include /home/user/conf/web/example.com/redirects.map;
}
```

Inside of the server block:

```nginx
if ($example_com_redirect) {
	return 301 $example_com_redirect;
}
```

`redirects.map` has one line per redirect, for example `/old-page /new-page;`. Create it before you save the directives.

Hestia does not manage files that you include. They are not part of the backup, they stay in the old folder when the domain is renamed, and they are deleted with the old configuration when the domain is moved to another user. After you change one, run `nginx -t && systemctl reload nginx`.

#### Moving your own configuration files into the fields

Directives in files that you added by hand, for example `/etc/nginx/conf.d/example.redirects.conf` and `/home/user/conf/web/example.com/nginx.conf_redirects`, can be moved into the fields:

1. Move these files to another folder as a backup. Remove the `nginx.ssl.conf_*` copy or link too. A variable that is defined in the file and in the field is refused. nginx keeps the loaded configuration until it is reloaded.
2. Paste the content of the file in `/etc/nginx/conf.d` into **Outside of the server block**, and the content of `nginx.conf_*` into **Inside of the server block**.
3. Save. If there is an error, correct it, or move the files back.

Leave files that the directives include, like `redirects.map`, where they are.

#### Good to know

- **Inactive directives**: if another change of the domain, like a new template or a restored backup, makes the web server refuse them, they are kept but not used. Admins get a notification, and the page shows the reason. Correct them, or check **I have reviewed them, activate them when I save**.
- **Deleted domains**: if other domains use a zone or variable of a domain that is deleted, their directives become inactive.
- **Disabled proxy**: on servers with nginx and Apache2, the nginx directives of a domain are deleted when its proxy is disabled.
- **Host names**: nginx does not start or reload if it can't resolve a host name in `proxy_pass` or `upstream`. Remove names that no longer exist, they affect all domains of the server.
- **`limit_req_zone`, `limit_conn_zone` and cache zones**: to change the key of a zone, also change its name. nginx can't change the key of a zone that is in use.
- **`log_format`**: can't be used here, nginx needs it before the first domain is loaded. Put it in a file in `/etc/nginx/conf.d/`.
- **Let's Encrypt**: a `return` inside of the server block also redirects the validation requests, so certificates are not renewed. Leave them out: `if ($uri !~ ^/\.well-known/) { return 301 https://www.example.net$request_uri; }`
- **Passwords**: don't add any. The owner of the domain can read the directives in a backup.
