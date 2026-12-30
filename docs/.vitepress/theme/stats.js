// Daily statistics served by the apt-stats Worker (workers/apt-stats): APT usage and GitHub stars.
export const STATS_URL = 'https://hestiacp.com/api/apt-stats.json';

const requests = new Map();

/** Fetch the statistics once per page load, shared by all components; null when unavailable */
export function loadStats(src = STATS_URL) {
	if (!requests.has(src)) {
		requests.set(
			src,
			fetch(src)
				.then((response) => (response.ok ? response.json() : null))
				.catch(() => null),
		);
	}
	return requests.get(src);
}
