<?php
use function Hestiacp\quoteshellarg\quoteshellarg;

$TAB = "WEB";

// Main include
include $_SERVER["DOCUMENT_ROOT"] . "/inc/main.php";

// View as someone else?
$user_query = [];
if ($_SESSION["userContext"] === "admin" && !empty($_GET["user"])) {
	$user = quoteshellarg($_GET["user"]);
	$user_plain = htmlentities($_GET["user"]);
	$user_query = ["user" => $_GET["user"]];
}

// Check domain argument
if (empty($_GET["domain"])) {
	header("Location: /list/web/");
	exit();
}

$v_domain = $_GET["domain"];
$domain_query = array_merge(["domain" => $v_domain], $user_query);

exec(
	HESTIA_CMD . "v-list-web-domain-git " . $user . " " . quoteshellarg($v_domain) . " json",
	$output,
	$return_var,
);
check_return_code_redirect($return_var, $output, "/list/web/");
$git = json_decode(implode("", $output), true)[$v_domain];
unset($output);

exec(
	HESTIA_CMD . "v-list-web-domain " . $user . " " . quoteshellarg($v_domain) . " json",
	$output,
	$return_var,
);
$data = json_decode(implode("", $output), true);
$v_suspended = ($data[$v_domain]["SUSPENDED"] ?? "no") === "yes";
unset($output);

// Log of the last deployment
exec(
	HESTIA_CMD . "v-list-web-domain-git-log " . $user . " " . quoteshellarg($v_domain),
	$output,
	$return_var,
);
$v_log = $return_var == 0 ? implode("\n", $output) : "";
unset($output);

$v_can_deploy = $read_only !== true && !$v_suspended && $git["MODE"] !== "off";
// The last deployment stopped because the folder has files of its own
$v_overwrite = !empty($_GET["overwrite"]) && empty($git["COMMIT"]);

// Render page
render_page($user, $TAB, "list_web_git");

// Back uri
$_SESSION["back"] = $_SERVER["REQUEST_URI"];

// Flush session messages
unset($_SESSION["error_msg"]);
unset($_SESSION["ok_msg"]);
