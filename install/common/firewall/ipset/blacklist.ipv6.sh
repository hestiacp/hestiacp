#!/bin/bash

# IPv6 counterpart of blacklist.sh
# Most of the lists used there are IPv4 only, so the sources differ.

BLACKLISTS=(
	"https://www.dan.me.uk/torlist/?exit"                         # TOR Exit Nodes (max. one download per 30 minutes)
	"https://www.spamhaus.org/drop/dropv6.txt"                    # Spamhaus Don't Route Or Peer List (DROPv6)
	"https://lists.blocklist.de/lists/all.txt"                    # blocklist.de attackers (mixed IPv4 / IPv6)
	"https://www.stopforumspam.com/downloads/listed_ip_7_ipv6.gz" # Stopforumspam last 7 days
)

# Extract the valid global unicast (2000::/3) addresses and networks from stdin.
# Every entry is expanded and its host bits are cleared, so different notations of
# the same network are seen as duplicates. "ipset restore" aborts on duplicates.
extract_ipv6() {
	awk '
		function hex2dec(str, i, value) {
			value = 0
			for (i = 1; i <= length(str); i++) {
				value = value * 16 + index("0123456789abcdef", substr(str, i, 1)) - 1
			}
			return value
		}

		function normalize(entry, parts, groups, halves, tail, n, m, i, prefix, bits, size, out) {
			prefix = 128
			n = split(entry, parts, "/")
			if (n > 2) return ""
			if (n == 2) {
				if (parts[2] !~ /^[0-9]+$/) return ""
				prefix = parts[2] + 0
			}
			# Anything larger than a /16 is more likely a broken list than a real entry
			if (prefix < 16 || prefix > 128) return ""
			if (parts[1] !~ /^[23][0-9a-f][0-9a-f][0-9a-f]:[0-9a-f:]*$/) return ""

			# Expand "::"
			n = split(parts[1], halves, "::")
			if (n > 2) return ""
			if (n == 2) {
				n = split(halves[1], groups, ":")
				m = split(halves[2], tail, ":")
				if (n + m > 7) return ""
				for (i = n + 1; i <= 8 - m; i++) groups[i] = "0"
				for (i = 1; i <= m; i++) groups[8 - m + i] = tail[i]
			} else if (split(parts[1], groups, ":") != 8) {
				return ""
			}

			for (i = 1; i <= 8; i++) {
				if (groups[i] !~ /^[0-9a-f]+$/ || length(groups[i]) > 4) return ""
				groups[i] = hex2dec(groups[i])
			}

			# Some lists publish a /64 as a bare "2001:db8:1:2::"
			if (entry !~ /\// && groups[5] + groups[6] + groups[7] + groups[8] == 0) prefix = 64

			out = ""
			for (i = 1; i <= 8; i++) {
				bits = prefix - (i - 1) * 16
				if (bits < 0) bits = 0
				if (bits > 16) bits = 16
				size = 2 ^ (16 - bits)
				out = out (i > 1 ? ":" : "") sprintf("%x", int(groups[i] / size) * size)
			}
			return out (prefix < 128 ? "/" prefix : "")
		}

		{
			count = split(tolower($0), tokens, /[^0-9a-z:.\/]+/)
			for (t = 1; t <= count; t++) {
				if (tokens[t] !~ /:.*:/) continue
				network = normalize(tokens[t])
				if (network != "") print network
			}
		}
	'
}

IP_BLACKLIST_TMP=$(mktemp)
for i in "${BLACKLISTS[@]}"; do
	IP_TMP=$(mktemp)
	((HTTP_RC = $(curl -L --connect-timeout 10 --max-time 10 -o "$IP_TMP" -s -w "%{http_code}" "$i")))
	if ((HTTP_RC == 200 || HTTP_RC == 302 || HTTP_RC == 0)); then # "0" because file:/// returns 000
		# gzip -f passes uncompressed lists through unchanged
		gzip -dcf < "$IP_TMP" | extract_ipv6 >> "$IP_BLACKLIST_TMP"
	elif ((HTTP_RC == 503)); then
		echo >&2 -e "\\nUnavailable (${HTTP_RC}): $i"
	else
		echo >&2 -e "\\nWarning: curl returned HTTP response code $HTTP_RC for URL $i"
	fi
	rm -f "$IP_TMP"
done

sort -u "$IP_BLACKLIST_TMP"
rm -f "$IP_BLACKLIST_TMP"
