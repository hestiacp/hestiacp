<script setup>
import { computed, onMounted, ref } from "vue";

const props = defineProps({
	src: { type: String, default: "/api/apt-stats.json" },
});

const NAMES = {
	bullseye: "Debian 11",
	bookworm: "Debian 12",
	trixie: "Debian 13",
	focal: "Ubuntu 20.04",
	jammy: "Ubuntu 22.04",
	noble: "Ubuntu 24.04",
	resolute: "Ubuntu 26.04",
};

const days = ref([]);

onMounted(async () => {
	try {
		const response = await fetch(props.src);
		if (response.ok) {
			days.value = (await response.json()).days ?? [];
		}
	} catch {
		// Stats are optional: leave the section hidden
	}
});

const latest = computed(() => days.value.at(-1));

const distributions = computed(() => {
	if (!latest.value) return [];
	const entries = Object.entries(latest.value.distributions ?? {}).sort((a, b) => b[1] - a[1]);
	const max = entries[0]?.[1] || 1;
	return entries.map(([codename, count]) => ({
		codename,
		name: NAMES[codename] ?? codename,
		count,
		width: `${Math.max((count / max) * 100, 1)}%`,
	}));
});

const date = computed(() =>
	latest.value
		? new Date(`${latest.value.date}T00:00:00Z`).toLocaleDateString("en", {
				day: "numeric",
				month: "long",
				year: "numeric",
				timeZone: "UTC",
			})
		: "",
);

const format = (n) => n.toLocaleString("en");
</script>

<template>
	<section v-if="latest && latest.uniqueIps > 0" class="AptStats">
		<h2 class="AptStats-title">
			<span class="AptStats-number">{{ format(latest.uniqueIps) }}</span> active installs
		</h2>
		<p class="AptStats-date">Unique IP addresses on {{ date }}</p>
		<ul class="AptStats-list">
			<li v-for="item in distributions" :key="item.codename" class="AptStats-row">
				<span class="AptStats-name">
					{{ item.name }} <span class="AptStats-codename">{{ item.codename }}</span>
				</span>
				<span class="AptStats-track">
					<span class="AptStats-bar" :style="{ width: item.width }"></span>
				</span>
				<span class="AptStats-count">{{ format(item.count) }}</span>
			</li>
		</ul>
	</section>
</template>

<style scoped>
.AptStats {
	max-width: 1152px;
	margin: 48px auto 0;
	padding: 24px;
	border-radius: 12px;
	background-color: var(--vp-c-bg-soft);
}

.AptStats-title {
	/* Reset the theme's default h2 spacing and divider line */
	margin: 0;
	padding: 0;
	border: 0;
	font-size: 1.5rem;
	font-weight: 600;
	line-height: 1.4;
	font-variant-numeric: tabular-nums;
}

.AptStats-date {
	margin: 4px 0 20px;
	color: var(--vp-c-text-2);
	font-size: 0.875rem;
}

.AptStats-list {
	margin: 0;
	padding: 0;
	list-style: none;
}

.AptStats-row {
	display: grid;
	grid-template-columns: 11rem 1fr 4.5rem;
	align-items: center;
	gap: 12px;
	padding: 4px 0;
	font-size: 0.9375rem;
}

.AptStats-codename {
	color: var(--vp-c-text-3);
	font-size: 0.8125rem;
}

.AptStats-track {
	height: 10px;
	border-radius: 5px;
	background-color: var(--vp-c-default-soft);
	overflow: hidden;
}

.AptStats-bar {
	display: block;
	height: 100%;
	border-radius: 5px;
	background-color: var(--vp-c-brand-1);
}

.AptStats-count {
	text-align: right;
	font-variant-numeric: tabular-nums;
}

.AptStats-number {
	display: inline-block;
	margin-left: 0px;
	font-size: 1.5rem;
	font-weight: 600;
	color: var(--vp-c-brand-1);
}

@media (max-width: 640px) {
	.AptStats-row {
		grid-template-columns: 1fr 4rem;
	}

	.AptStats-track {
		grid-column: 1 / -1;
		grid-row: 2;
	}
}
</style>
