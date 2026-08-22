<?php
use function Hestiacp\quoteshellarg\quoteshellarg;

ob_start();
$TAB = "WEB";

// Main include
include $_SERVER["DOCUMENT_ROOT"] . "/inc/main.php";

// Get all user domains (also used to populate/validate the "subdomain of" picker)
$subdomain_grouping_enabled = is_subdomain_grouping_enabled();
exec(HESTIA_CMD . "v-list-web-domains " . $user . " json", $output, $return_var);
$user_domains_data = json_decode(implode("", $output), true);
ksort($user_domains_data);
if ($subdomain_grouping_enabled) {
	$user_domains_data = group_domains_by_parent($user_domains_data);
}
$user_domains = array_keys($user_domains_data);
unset($output);

// Check POST request
if (!empty($_POST["ok"]) && $read_only !== true) {
	// Check token
	verify_csrf($_POST);

	// Check for empty fields
	if (empty($_POST["v_domain"])) {
		$errors[] = _("Domain");
	}
	exec(HESTIA_CMD . "v-list-user-ips " . $user . " json", $output, $return_var);
	$ips = json_decode(implode("", $output), true) ?? [];
	unset($output);
	$ips_v6 = array_filter($ips, fn($ip) => strpos($ip, ":") !== false, ARRAY_FILTER_USE_KEY);
	// IPv6-only servers: the domain gets the IPv6 address of the user only
	$has_ipv4 = count($ips_v6) < count($ips);
	if (empty($_POST["v_ip"]) && $has_ipv4) {
		$errors[] = _("IP Address");
	}

	if (!empty($errors[0])) {
		foreach ($errors as $i => $error) {
			if ($i == 0) {
				$error_msg = $error;
			} else {
				$error_msg = $error_msg . ", " . $error;
			}
		}
		$_SESSION["error_msg"] = sprintf(_('Field "%s" can not be blank.'), $error_msg);
	}

	// IPv6 address of the domain, only addresses available to the user are accepted.
	// Without the field the first IPv6 address of the user is assigned.
	$v_ip6_arg = "";
	if (isset($_POST["v_ip6"]) && empty($_SESSION["error_msg"])) {
		if ($_POST["v_ip6"] === "") {
			if (empty($_POST["v_ip"])) {
				$_SESSION["error_msg"] = _(
					"A domain must have at least one IP address (IPv4 or IPv6).",
				);
			}
			$v_ip6_arg = " '' '' '' 'none'";
		} elseif (array_key_exists($_POST["v_ip6"], $ips_v6)) {
			$v_ip6_arg = " '' '' '' " . quoteshellarg($_POST["v_ip6"]);
		} else {
			$_SESSION["error_msg"] = _("Invalid IPv6 address.");
		}
	}

	// If a parent domain was picked, only trust one that is really one of the
	// user's own domains, then build the full domain from label + parent
	if ($subdomain_grouping_enabled && !empty($_POST["v_parent_domain"])) {
		if (!in_array($_POST["v_parent_domain"], $user_domains, true)) {
			$_SESSION["error_msg"] = _("Invalid parent domain selected.");
		} else {
			$_POST["v_domain"] =
				trim($_POST["v_domain"], ". \t\n\r\0\x0B") . "." . $_POST["v_parent_domain"];
		}
	}

	// Set domain to lowercase and remove www prefix
	$v_domain = preg_replace("/^www\./i", "", $_POST["v_domain"]);
	$v_domain = strtolower($v_domain);

	// Define domain ip address
	$v_ip = quoteshellarg($_POST["v_ip"] ?? "");

	// Using public IP instead of internal IP when creating DNS
	// Gets public IP from 'v-list-user-ips' command (that reads /hestia/data/ips/ip), precisely from 'NAT' field
	$v_public_ip = $v_ip;
	$v_clean_ip = $_POST["v_ip"] ?? ""; // clean_ip = IP without quotas
	if (
		isset($ips[$v_clean_ip]) &&
		isset($ips[$v_clean_ip]["NAT"]) &&
		trim($ips[$v_clean_ip]["NAT"]) != ""
	) {
		$v_public_ip = trim($ips[$v_clean_ip]["NAT"]);
		$v_public_ip = quoteshellarg($v_public_ip);
	}

	// Define domain aliases
	$v_aliases = "";

	// Define proxy extensions
	$_POST["v_proxy_ext"] = "";

	exec(HESTIA_CMD . "v-list-user " . $user . " json", $output, $return_var);
	$user_config = json_decode(implode("", $output), true);
	unset($output);

	$v_template = $user_config[$user_plain]["WEB_TEMPLATE"];
	$v_backend_template = $user_config[$user_plain]["BACKEND_TEMPLATE"];
	$v_proxy_template = $user_config[$user_plain]["PROXY_TEMPLATE"];

	// Add web domain
	if (empty($_SESSION["error_msg"])) {
		exec(
			HESTIA_CMD .
				"v-add-web-domain " .
				$user .
				" " .
				quoteshellarg($v_domain) .
				" " .
				$v_ip .
				$v_ip6_arg,
			$output,
			$return_var,
		);
		check_return_code($return_var, $output);
		unset($output);
		$domain_added = empty($_SESSION["error_msg"]);
	}

	if (empty($_POST["v_dns"])) {
		$_POST["v_dns"] = "no";
	}
	if (empty($_POST["v_mail"])) {
		$_POST["v_mail"] = "no";
	}
	// Add DNS domain
	if ($_POST["v_dns"] == "on" && empty($_SESSION["error_msg"])) {
		// Publish AAAA records only for the IPv6 address the web domain listens on
		exec(
			HESTIA_CMD . "v-list-web-domain " . $user . " " . quoteshellarg($v_domain) . " json",
			$output,
			$return_var,
		);
		$web_domain = json_decode(implode("", $output), true);
		unset($output);
		$v_ip6 = $web_domain[$v_domain]["IP6"] ?? "";

		exec(
			HESTIA_CMD .
				"v-add-dns-domain " .
				$user .
				" " .
				quoteshellarg($v_domain) .
				" " .
				$v_public_ip .
				" '' '' '' '' '' '' '' '' 'no' '' " .
				quoteshellarg($v_ip6),
			$output,
			$return_var,
		);
		check_return_code($return_var, $output);
		unset($output);
	}

	// Add mail domain
	if ($_POST["v_mail"] == "on" && empty($_SESSION["error_msg"])) {
		exec(
			HESTIA_CMD . "v-add-mail-domain " . $user . " " . quoteshellarg($v_domain),
			$output,
			$return_var,
		);
		check_return_code($return_var, $output);
		unset($output);
	}

	// Flush field values on success
	if (empty($_SESSION["error_msg"])) {
		$_SESSION["ok_msg"] = htmlify_trans(
			sprintf(_("Domain {%s} has been created successfully."), htmlentities($v_domain)),
			"</a>",
			'<a href="/edit/web/?domain=' . htmlentities($v_domain) . '">',
		);
		unset($v_domain);
		unset($v_aliases);
	}
}
// Define user variables
$v_aliases = "";

// List user package
exec(HESTIA_CMD . "v-list-user " . $user . " json", $output, $return_var);
$user_config = json_decode(implode("", $output), true);
unset($output);
// List web templates and set default values
exec(HESTIA_CMD . "v-list-web-templates json", $output, $return_var);
// The "app" template is selected through web domain apps (/add/app/)
$templates = array_values(array_diff((array) json_decode(implode("", $output), true), ["app"]));
unset($output);
$v_template = !empty($_POST["v_template"])
	? $_POST["v_template"]
	: $user_config[$user_plain]["WEB_TEMPLATE"];
// List backend templates
if (!empty($_SESSION["WEB_BACKEND"])) {
	exec(HESTIA_CMD . "v-list-web-templates-backend json", $output, $return_var);
	$backend_templates = json_decode(implode("", $output), true);
	unset($output);
	$v_backend_template = !empty($_POST["v_backend_template"])
		? $_POST["v_backend_template"]
		: $user_config[$user_plain]["BACKEND_TEMPLATE"];
}

// List proxy templates
if (!empty($_SESSION["PROXY_SYSTEM"])) {
	exec(HESTIA_CMD . "v-list-web-templates-proxy json", $output, $return_var);
	$proxy_templates = array_values(
		array_diff((array) json_decode(implode("", $output), true), ["app"]),
	);
	unset($output);
	$v_proxy_template = !empty($_POST["v_proxy_template"])
		? $_POST["v_proxy_template"]
		: $user_config[$user_plain]["PROXY_TEMPLATE"];
}

// List IP addresses, split into IPv4 and IPv6 for separate dropdowns
exec(HESTIA_CMD . "v-list-user-ips " . $user . " json", $output, $return_var);
$ips = json_decode(implode("", $output), true) ?? [];
unset($output);
$ips_v4 = array_filter($ips, fn($ip) => strpos($ip, ":") === false, ARRAY_FILTER_USE_KEY);
$ips_v6 = array_filter($ips, fn($ip) => strpos($ip, ":") !== false, ARRAY_FILTER_USE_KEY);
// Preselect the IPv6 address v-add-web-domain assigns by default, dedicated before shared
if (isset($_POST["v_ip6"]) && !empty($_SESSION["error_msg"])) {
	$v_ip6 = $_POST["v_ip6"];
} else {
	$ips_v6_dedicated = array_filter($ips_v6, fn($value) => $value["OWNER"] == $user_plain);
	$v_ip6 = array_key_first($ips_v6_dedicated) ?? (array_key_first($ips_v6) ?? "");
}

$accept = $_GET["accept"] ?? "";
$add_mode =
	$subdomain_grouping_enabled && ($_POST["type"] ?? ($_GET["type"] ?? "")) === "subdomain"
		? "subdomain"
		: "domain";

$v_domain = $_POST["domain"] ?? "";

// Render page
render_page($user, $TAB, "add_web");

// Flush session messages
unset($_SESSION["error_msg"]);
unset($_SESSION["ok_msg"]);
