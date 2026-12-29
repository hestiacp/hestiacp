<?php
// Shared steps of the Control Panel login, used by the password login (/login/) and
// the passkey login (/login/passkey/) after the user has been authenticated.

use function Hestiacp\quoteshellarg\quoteshellarg;

/**
 * Checks whether the user may log in to the Control Panel: the login is not disabled and the
 * IP address is in the allow list, if the user has one. A refused login is logged.
 *
 * @param string $user username
 * @param array $user_data the user from v-list-user json
 * @param string $ip IP address of the client
 * @param string $session_id session id written to the auth log
 * @return bool
 */
function is_login_allowed($user, $user_data, $ip, $session_id) {
	$reason = "";
	if ($user_data["LOGIN_DISABLED"] === "yes") {
		$reason = "Login disabled for this user";
	} elseif ($user_data["LOGIN_USE_IPLIST"] === "yes") {
		$allowed_ips = array_map("trim", explode(",", $user_data["LOGIN_ALLOW_IPS"]));
		if (!in_array($ip, $allowed_ips, true)) {
			$reason = "IP address not in allowed list";
		}
	}
	if ($reason === "") {
		return true;
	}

	sleep(2);
	exec(
		HESTIA_CMD .
			"v-log-user-login " .
			quoteshellarg($user) .
			" " .
			quoteshellarg($ip) .
			" failed " .
			quoteshellarg($session_id) .
			" " .
			quoteshellarg($_SERVER["HTTP_USER_AGENT"] ?? "") .
			" yes " .
			quoteshellarg($reason),
		$output,
		$return_var,
	);
	return false;
}

/**
 * Starts the Control Panel session of an authenticated user, logs the login and returns the
 * URL the browser should be redirected to.
 *
 * @param array $data the user from v-list-user json
 * @param string $ip IP address of the client
 * @param string $session_id session id written to the auth log
 * @param bool $authlog whether to also log the successful login to the system auth.log
 * @return string
 */
function start_user_session($data, $ip, $session_id, $authlog = false) {
	// Define session user
	$user = key($data);
	$_SESSION["user"] = $user;

	// Log successful login attempt
	exec(
		HESTIA_CMD .
			"v-log-user-login " .
			quoteshellarg($user) .
			" " .
			quoteshellarg($ip) .
			" success " .
			quoteshellarg($session_id) .
			" " .
			quoteshellarg($_SERVER["HTTP_USER_AGENT"] ?? "") .
			($authlog ? " yes" : ""),
		$output,
		$return_var,
	);
	unset($output);

	$_SESSION["LAST_ACTIVITY"] = time();

	// Define user role / context
	$_SESSION["userContext"] = $data[$user]["ROLE"];

	// Set active user theme on login
	$_SESSION["userTheme"] = $data[$user]["THEME"];
	if ($_SESSION["POLICY_USER_CHANGE_THEME"] !== "yes") {
		unset($_SESSION["userTheme"]);
	}

	$_SESSION["userSortOrder"] = !empty($data[$user]["PREF_UI_SORT"])
		? $data[$user]["PREF_UI_SORT"]
		: "name";

	// Define language
	exec(HESTIA_CMD . "v-list-sys-languages json", $output, $return_var);
	$languages = json_decode(implode("", $output), true);
	$_SESSION["language"] = in_array($data[$user]["LANGUAGE"], $languages)
		? $data[$user]["LANGUAGE"]
		: "en";

	// Regenerate session id to prevent session fixation
	session_regenerate_id(true);

	// Redirect request to control panel interface
	if (!empty($_SESSION["request_uri"])) {
		$url = $_SESSION["request_uri"];
		unset($_SESSION["request_uri"]);
		return $url;
	}
	if ($_SESSION["userContext"] === "admin") {
		return "/list/user/";
	}
	if ($data[$user]["WEB_DOMAINS"] != "0") {
		return "/list/web/";
	} elseif ($data[$user]["DNS_DOMAINS"] != "0") {
		return "/list/dns/";
	} elseif ($data[$user]["MAIL_DOMAINS"] != "0") {
		return "/list/mail/";
	} elseif ($data[$user]["DATABASES"] != "0") {
		return "/list/db/";
	} elseif ($data[$user]["CRON_JOBS"] != "0") {
		return "/list/cron/";
	} elseif ($data[$user]["BACKUPS"] != "0") {
		return "/list/backup/";
	}
	return "/error/";
}
