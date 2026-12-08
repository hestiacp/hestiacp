<script setup>
import { onMounted, ref } from "vue";

const props = defineProps({
	repo: { type: String, default: "hestiacp/hestiacp" },
});

const CACHE_KEY = `github-stars:${props.repo}`;
const CACHE_MS = 3_600_000;

const stars = ref(null);

onMounted(async () => {
	try {
		const cached = JSON.parse(localStorage.getItem(CACHE_KEY) ?? "null");
		if (cached && Date.now() - cached.time < CACHE_MS) {
			stars.value = cached.stars;
			return;
		}
		// Unauthenticated GitHub API: 60 requests per hour per visitor IP, hence the cache
		const response = await fetch(`https://api.github.com/repos/${props.repo}`);
		if (!response.ok) return;
		const { stargazers_count } = await response.json();
		stars.value = stargazers_count;
		localStorage.setItem(CACHE_KEY, JSON.stringify({ stars: stargazers_count, time: Date.now() }));
	} catch {
		// Show the button without a count
	}
});

const format = (n) =>
	new Intl.NumberFormat("en", { notation: "compact", maximumFractionDigits: 1 }).format(n);
</script>

<template>
	<div class="GitHubStars">
		<a
			class="GitHubStars-button"
			:href="`https://github.com/${repo}`"
			target="_blank"
			rel="noopener"
			:aria-label="stars === null ? 'GitHub' : `GitHub, ${stars} stars`"
		>
			<svg class="GitHubStars-logo" viewBox="0 0 24 24" aria-hidden="true">
				<path
					fill="currentColor"
					d="M12 .297c-6.63 0-12 5.373-12 12 0 5.303 3.438 9.8 8.205 11.385.6.113.82-.258.82-.577 0-.285-.01-1.04-.015-2.04-3.338.724-4.042-1.61-4.042-1.61C4.422 18.07 3.633 17.7 3.633 17.7c-1.087-.744.084-.729.084-.729 1.205.084 1.838 1.236 1.838 1.236 1.07 1.835 2.809 1.305 3.495.998.108-.776.417-1.305.76-1.605-2.665-.3-5.466-1.332-5.466-5.93 0-1.31.465-2.38 1.235-3.22-.135-.303-.54-1.523.105-3.176 0 0 1.005-.322 3.3 1.23.96-.267 1.98-.399 3-.405 1.02.006 2.04.138 3 .405 2.28-1.552 3.285-1.23 3.285-1.23.645 1.653.24 2.873.12 3.176.765.84 1.23 1.91 1.23 3.22 0 4.61-2.805 5.625-5.475 5.92.42.36.81 1.096.81 2.22 0 1.606-.015 2.896-.015 3.286 0 .315.21.69.825.57C20.565 22.092 24 17.592 24 12.297c0-6.627-5.373-12-12-12"
				/>
			</svg>
			<template v-if="stars !== null">
				<span class="GitHubStars-divider" aria-hidden="true"></span>
				<svg class="GitHubStars-star" viewBox="0 0 24 24" aria-hidden="true">
					<path
						fill="none"
						stroke="currentColor"
						stroke-width="2"
						stroke-linejoin="round"
						d="m12 2.5 2.94 5.96 6.56.95-4.75 4.63 1.12 6.54L12 17.5l-5.87 3.08 1.12-6.54L2.5 9.41l6.56-.95z"
					/>
				</svg>
				<span class="GitHubStars-count">{{ format(stars) }}</span>
			</template>
		</a>
	</div>
</template>

<style scoped>
.GitHubStars {
	display: none;
	align-items: center;

	/* Same divider the theme draws between the dark/light toggle and the social icons */
	&::before {
		margin: 0 16px;
		width: 1px;
		height: 24px;
		background-color: var(--vp-c-divider);
		content: "";
	}

	@media (min-width: 768px) {
		display: flex;
	}
}

.GitHubStars-button {
	display: flex;
	align-items: center;
	gap: 8px;
	height: 36px;
	padding: 0 12px;
	border: 1px solid var(--vp-c-divider);
	border-radius: 8px;
	color: var(--vp-c-text-1);
	font-size: 14px;
	font-weight: 500;
	text-decoration: none;
	transition:
		border-color 0.25s,
		color 0.25s;

	&:hover {
		border-color: var(--vp-c-brand-1);
	}
}

.GitHubStars-logo {
	width: 20px;
	height: 20px;
}

.GitHubStars-divider {
	width: 1px;
	height: 18px;
	background-color: var(--vp-c-divider);
}

.GitHubStars-star {
	width: 16px;
	height: 16px;
	color: #e3b341;
}

.GitHubStars-count {
	font-variant-numeric: tabular-nums;
}
</style>
