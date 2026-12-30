# APT usage statistics worker

Counts unique IPs requesting `/dists/<codename>/InRelease` from the `hestia` R2 bucket once a day,
using the R2 Data Access Logs in Workers Observability. Only counts are stored, never IP addresses.
The result is served at `https://hestiacp.com/api/apt-stats.json` and shown on the home page by
`docs/.vitepress/theme/components/AptStats.vue`, so the website does not need a rebuild.

## Deploy

```bash
cd workers/apt-stats
npx wrangler kv namespace create STATS # put the id in wrangler.toml
npx wrangler secret put CF_API_TOKEN   # token with Account > Workers Observability > Edit
npx wrangler secret put GITHUB_TOKEN   # GitHub token without permissions, for the star count
npx wrangler deploy
```

Fill the history right away (the last 6 days are still in the logs) instead of waiting for the cron:

```bash
curl -X POST -H "Authorization: Bearer $CF_API_TOKEN" https://hestiacp.com/api/apt-stats.json
```

## Output

```json
{
	"days": [
		{
			"date": "2026-12-07",
			"uniqueIps": 190,
			"distributions": { "noble": 120, "bookworm": 80 }
		}
	],
	"updated": "2026-12-08T01:30:02.000Z"
}
```

`uniqueIps` is the total for the day. A server can request several codenames, so the per-codename
numbers can add up to more than the total.
