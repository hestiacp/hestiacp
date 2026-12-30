/**
 * Daily APT usage statistics for the Hestia R2 bucket.
 *
 * R2 Data Access Logs are stored in Workers Observability (dataset "r2", 7 days retention),
 * so we let the Telemetry Query API do the counting and only store the small daily result:
 *
 *   - unique IPs that requested /dists/<codename>/InRelease (all codenames together)
 *   - unique IPs per codename (focal, jammy, noble, bullseye, bookworm, trixie, ...)
 *
 * No IP addresses are stored or published, only counts.
 *
 * It also stores the GitHub star count, so website visitors never contact GitHub themselves.
 *
 * The result is kept in KV as one JSON document (last HISTORY_DAYS days) and served at
 * the route configured in wrangler.toml, so the website reads it at runtime and never
 * needs a rebuild.
 */

const DAY_MS = 86_400_000;
const STATS_KEY = 'apt-stats.json';
const IN_RELEASE = /^\/dists\/([a-z0-9-]+)\/InRelease$/;

export default {
	async scheduled(_controller, env, ctx) {
		ctx.waitUntil(updateStats(env));
	},

	async fetch(request, env) {
		const headers = {
			'access-control-allow-origin': '*',
			'cache-control': 'public, max-age=3600',
			'content-type': 'application/json; charset=utf-8',
		};

		// Manual refresh, e.g. right after deploying: POST /api/apt-stats.json with the API token
		if (request.method === 'POST') {
			if (request.headers.get('authorization') !== `Bearer ${env.CF_API_TOKEN}`) {
				return new Response('Unauthorized', { status: 401 });
			}
			try {
				return new Response(JSON.stringify(await updateStats(env)), { headers });
			} catch (error) {
				console.error(error);
				return new Response(`Refresh failed: ${error.message}\n`, { status: 500 });
			}
		}

		if (request.method !== 'GET' && request.method !== 'HEAD') {
			return new Response('Method not allowed', { status: 405 });
		}

		const stats = (await env.STATS.get(STATS_KEY).catch(() => null)) ?? '{"days":[]}';
		return new Response(stats, { headers });
	},
};

/**
 * Fill in every completed UTC day that is still within log retention but missing from the
 * history, so a failed or skipped run is repaired automatically the next day.
 */
async function updateStats(env) {
	const historyDays = Number(env.HISTORY_DAYS || 90);
	const history = (await env.STATS.get(STATS_KEY, 'json')) ?? { days: [] };
	const known = new Set(history.days.map((d) => d.date));

	const todayStart = Math.floor(Date.now() / DAY_MS) * DAY_MS;
	// Logs are kept 7 days; the oldest day may be partially expired, so look back 6.
	for (let i = 6; i >= 1; i--) {
		const from = todayStart - i * DAY_MS;
		const date = new Date(from).toISOString().slice(0, 10);
		// Recompute every day whose logs are still complete (late logs, earlier failures);
		// the oldest day may be partially expired, so only fill it in when missing.
		if (known.has(date) && i === 6) continue;
		// End 1 ms early: a window of exactly 24 hours makes the Telemetry API switch to
		// sampled data (abr_level 10), which undercounts unique IPs about 3x.
		let day;
		try {
			day = await queryDay(env, from, from + DAY_MS - 1);
		} catch (error) {
			console.error(`${date}: ${error.message}`); // keep the stored value, retry next run
			continue;
		}
		history.days = history.days.filter((d) => d.date !== date);
		history.days.push({ date, ...day });
	}

	// Days without data (before logging was enabled, or a failed log delivery) are left out
	history.days = history.days.filter((d) => d.uniqueIps > 0);

	history.days.sort((a, b) => a.date.localeCompare(b.date));
	history.days = history.days.slice(-historyDays);
	history.github = (await fetchGitHub(env)) ?? history.github;
	history.updated = new Date().toISOString();

	await env.STATS.put(STATS_KEY, JSON.stringify(history));
	return history;
}

async function queryDay(env, from, to) {
	const filters = [
		{ key: 'bucket', operation: 'eq', type: 'string', value: env.BUCKET },
		{ key: 'request.uri', operation: 'regex', type: 'string', value: IN_RELEASE.source },
	];
	const uniqueIps = {
		operator: 'uniq',
		key: 'requestMetadata.ip',
		keyType: 'string',
		alias: 'unique_ips',
	};

	// Total and per-codename need separate queries: the same server can request
	// several codenames, so per-codename numbers do not add up to the total.
	const [total, perUri] = await Promise.all([
		telemetryQuery(env, { from, to }, { filters, calculations: [uniqueIps] }),
		telemetryQuery(
			env,
			{ from, to },
			{
				filters,
				calculations: [uniqueIps],
				groupBys: [{ type: 'string', value: 'request.uri' }],
				orderBy: { value: 'unique_ips', order: 'desc' },
			},
		),
	]);

	const distributions = {};
	for (const row of aggregates(perUri)) {
		const uri = row.groups?.find((g) => g.key === 'request.uri')?.value;
		const codename = IN_RELEASE.exec(uri ?? '')?.[1];
		if (codename) {
			distributions[codename] = (distributions[codename] ?? 0) + Number(row.value ?? 0);
		}
	}

	return {
		uniqueIps: Number(aggregates(total)[0]?.value ?? 0),
		distributions,
	};
}

/** Star count of the GitHub repository; null on failure, so the previous value is kept */
async function fetchGitHub(env) {
	const repo = env.GITHUB_REPO || 'hestiacp/hestiacp';
	try {
		const headers = {
			accept: 'application/vnd.github+json',
			'user-agent': 'hestia-apt-stats',
		};
		// Without a token GitHub allows 60 requests per hour per IP, and Workers share their
		// outgoing IPs, so unauthenticated requests are often refused. Any token works: the
		// repository is public, so it needs no permissions.
		if (env.GITHUB_TOKEN) {
			headers.authorization = `Bearer ${env.GITHUB_TOKEN}`;
		}
		const response = await fetch(`https://api.github.com/repos/${repo}`, { headers });
		if (!response.ok) {
			console.error(
				`GitHub API returned HTTP ${response.status}: ${(await response.text()).slice(0, 200)}`,
			);
			return null;
		}
		const { stargazers_count } = await response.json();
		return Number.isInteger(stargazers_count) ? { repo, stars: stargazers_count } : null;
	} catch (error) {
		console.error(error);
		return null;
	}
}

function aggregates(result) {
	return result?.calculations?.find((c) => c.alias === 'unique_ips')?.aggregates ?? [];
}

async function telemetryQuery(env, timeframe, parameters) {
	const response = await fetch(
		`https://api.cloudflare.com/client/v4/accounts/${env.CF_ACCOUNT_ID}/workers/observability/telemetry/query`,
		{
			method: 'POST',
			headers: {
				authorization: `Bearer ${env.CF_API_TOKEN}`,
				'content-type': 'application/json',
			},
			body: JSON.stringify({
				queryId: 'hestia-apt-stats',
				timeframe,
				view: 'calculations',
				limit: 100,
				parameters: { datasets: ['r2'], ...parameters },
			}),
		},
	);

	const text = await response.text();
	let body = null;
	try {
		body = JSON.parse(text);
	} catch {
		// Reported below with the raw response text
	}
	if (!response.ok || !body?.success) {
		throw new Error(
			`Telemetry query failed (HTTP ${response.status}): ${body ? JSON.stringify(body.errors ?? body) : text.slice(0, 500)}`,
		);
	}
	// Sampled results are not extrapolated for uniq, so the count would be far too low.
	// Fail instead of storing it; the day is retried on the next run while still in retention.
	const abrLevel = Number(body.result?.statistics?.abr_level ?? 1);
	if (abrLevel > 1) {
		throw new Error(
			`Telemetry query was sampled (abr_level ${abrLevel}), unique IP counts would be too low`,
		);
	}
	return body.result;
}
