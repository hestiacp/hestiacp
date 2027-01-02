<?php
$TAB = "WEB";

// Main include
include $_SERVER["DOCUMENT_ROOT"] . "/inc/main.php";
require_once $_SERVER["DOCUMENT_ROOT"] . "/inc/domain_sorting.php";

// Data
exec(HESTIA_CMD . "v-list-web-domains " . $user . " 'json'", $output, $return_var);
$data = json_decode(implode("", $output), true);
$domain_sort_keys = get_domain_sort_keys(array_keys($data));
if ($_SESSION["userSortOrder"] == "name") {
	$data = sort_domains_by_name($data, $domain_sort_keys);
} else {
	$data = array_reverse($data, true);
}
$ips = json_decode(shell_exec(HESTIA_CMD . "v-list-sys-ips json"), true);

// Web domain apps (hide the app actions if the feature is not available)
unset($output);
exec(HESTIA_CMD . "v-list-web-domain-apps " . $user . " json", $output, $return_var);
$apps = $return_var == 0 ? json_decode(implode("", $output), true) : [];
if (!is_array($apps)) {
	$apps = [];
}
$apps_can_add = $return_var == 0 && can_add_web_apps($user_plain);
$apps_enabled = $apps_can_add || !empty($apps);
unset($output);

// Render page
render_page($user, $TAB, "list_web");

// Back uri
$_SESSION["back"] = $_SERVER["REQUEST_URI"];
