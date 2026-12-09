---
aside: false
---

# Privacy policy

Last updated: December 9, 2026

This policy explains which personal data we process when you visit hestiacp.com or when your server downloads Hestia packages from our APT repository. We collect as little as possible: this website uses no cookies, no analytics and no tracking.

## Who is responsible

The Hestia Control Panel project, based in Switzerland, is responsible for the processing described here. You can contact us about privacy at <info@hestiacp.com>.

This policy follows the Swiss Federal Act on Data Protection (FADP) and, where it applies to visitors and users in the European Union, the General Data Protection Regulation (GDPR).

## What we collect and why

### Visiting this website

The website is hosted on **Cloudflare Pages**. To deliver pages and protect the site against abuse, Cloudflare processes technical data of every request, such as your IP address, browser type and the page requested. We do not use this data to identify visitors. See the [Cloudflare privacy policy](https://www.cloudflare.com/privacypolicy/).

The statistics on the home page and the GitHub star count in the menu are loaded from hestiacp.com itself. Your browser does not contact GitHub or any other third party to show them.

Your browser stores one setting locally: your choice between the light and dark theme. It never leaves your device.

### Searching the documentation

The search box is provided by **Algolia DocSearch**. Only when you use it, your search terms and technical data such as your IP address are sent to Algolia to return results. See the [Algolia privacy policy](https://www.algolia.com/policies/privacy/).

### Downloading Hestia packages (APT repository)

Our APT repository (apt.hestiacp.com) is hosted on **Cloudflare R2**. When a server downloads packages or checks for updates, the request is logged with:

- the IP address of the server
- the requested file, for example `/dists/noble/InRelease`
- the user agent, for example `Debian APT-HTTP/1.3`
- the date and time, the response status and the Cloudflare data center

We use these logs to count once a day how many unique servers checked for updates, in total and per operating system version. This helps us decide which distributions to support and is shown on our home page. Only these totals are stored and published, never IP addresses or anything else that identifies a server. We do this in our legitimate interest in understanding how Hestia is used (for the GDPR: Article 6(1)(f)).

## How long we keep it

| Data                                     | Retention                                        |
| ---------------------------------------- | ------------------------------------------------ |
| APT repository access logs               | 7 days, then deleted automatically by Cloudflare |
| Daily totals (no personal data)          | 90 days                                          |
| Website requests processed by Cloudflare | According to the Cloudflare privacy policy       |
| Search requests processed by Algolia     | According to the Algolia privacy policy          |

## Service providers

| Provider   | Used for                                                       |
| ---------- | -------------------------------------------------------------- |
| Cloudflare | Website hosting, APT repository, access logs, daily statistics |
| Algolia    | Documentation search                                           |

Both providers may process data outside Switzerland and the European Union, under the safeguards described in their privacy policies.

Links to other sites, such as GitHub, our forum, the demo server, X and Facebook, are covered by the privacy policies of those sites.

## Your rights

You have the right to access, correct or delete your personal data and to object to its processing. You can file a complaint with the Swiss [Federal Data Protection and Information Commissioner (FDPIC)](https://www.edoeb.admin.ch/) or, if you live in the European Union, with the data protection authority in your country. As we only keep APT access logs for 7 days and do not link them to people, we can often not identify your data. Contact us at the address above with any question or request.
