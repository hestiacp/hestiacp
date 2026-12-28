<?php
use function Hestiacp\quoteshellarg\quoteshellarg;

ob_start();
include $_SERVER["DOCUMENT_ROOT"] . "/inc/main.php";

// Check token
verify_csrf($_GET);

// Update as someone else?
$user_query = [];
if ($_SESSION["userContext"] === "admin" && !empty($_GET["user"])) {
	$user = quoteshellarg($_GET["user"]);
	$user_query = ["user" => $_GET["user"]];
}

if ($read_only === true || empty($_GET["domain"])) {
	header("Location: /list/web/");
	exit();
}

$domain = $_GET["domain"];
$query = array_merge(["domain" => $domain], $user_query);

if (!empty($_GET["commit"])) {
	$command = "v-rollback-web-domain-git " . $user . " " . quoteshellarg($domain);
	$command .= " " . quoteshellarg($_GET["commit"]);
} else {
	$command = "v-deploy-web-domain-git " . $user . " " . quoteshellarg($domain);
	$command .= !empty($_GET["overwrite"]) ? " yes" : " no";
}

// The post-deployment command can take a few minutes:
// do not time out and do not keep the session locked meanwhile
set_time_limit(0);
session_write_close();

exec(HESTIA_CMD . $command . " 2>&1", $output, $return_var);

session_start();
if ($return_var == 0) {
	$_SESSION["ok_msg"] = _("The deployment has finished.");
} elseif ($return_var == 4 && empty($_GET["commit"])) {
	// E_EXISTS: nothing was changed
	$_SESSION["error_msg"] = _(
		"The directory already has files that do not come from the repository. Nothing has been changed.",
	);
	$query["overwrite"] = "yes";
} else {
	$_SESSION["error_msg"] = sprintf(
		_("The deployment failed (error code %s). See the log below."),
		$return_var,
	);
}

header("Location: /list/web/git/?" . http_build_query($query));
exit();
