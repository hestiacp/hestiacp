import { parseAndSortIpLists } from './helpers';

// Populates the "Data Source" select with various IP lists on the New IP List page
export default function handleIpListDataSource() {
	const dataSourceSelect = document.querySelector('.js-datasource-select');

	if (!dataSourceSelect) {
		return;
	}

	// Parse IP lists from HTML, sorted alphabetically per IP version
	const { countryIplists, countryIpv6lists, blacklistIplists, blacklistIpv6lists } =
		dataSourceSelect.dataset;
	const countryIpLists = parseIpLists(countryIplists, countryIpv6lists);
	const blacklistIpLists = parseIpLists(blacklistIplists, blacklistIpv6lists);

	// Add IP lists to the "Data Source" select
	addIPListsToSelect(dataSourceSelect, Alpine.store('globals').BLACKLIST, blacklistIpLists);
	addIPListsToSelect(dataSourceSelect, Alpine.store('globals').IPVERSE, countryIpLists);

	// Select the IP version that belongs to the chosen IP list
	dataSourceSelect.addEventListener('change', () => {
		const ipVersion = dataSourceSelect.selectedOptions[0]?.dataset.ipVersion;
		const ipVersionSelect = document.querySelector('#v_ipver');
		if (ipVersion && ipVersionSelect) {
			ipVersionSelect.value = ipVersion;
		}
	});
}

function parseIpLists(ipv4Lists, ipv6Lists) {
	return [
		...parseAndSortIpLists(ipv4Lists).map((ipList) => ({ ...ipList, ipVersion: 'v4' })),
		...parseAndSortIpLists(ipv6Lists).map((ipList) => ({ ...ipList, ipVersion: 'v6' })),
	];
}

function addIPListsToSelect(dataSourceSelect, label, ipLists) {
	// Add a disabled option as a label
	addOption(dataSourceSelect, label, '', true);

	// Add IP lists to the select element
	ipLists.forEach((ipList) => {
		addOption(dataSourceSelect, ipList.name, ipList.source, false, ipList.ipVersion);
	});
}

function addOption(element, text, value, disabled, ipVersion) {
	const option = document.createElement('option');
	option.text = text;
	option.value = value;
	if (disabled) {
		option.disabled = true;
	}
	if (ipVersion) {
		option.dataset.ipVersion = ipVersion;
	}
	element.append(option);
}
