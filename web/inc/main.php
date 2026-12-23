<?php
session_start();

use PHPMailer\PHPMailer\PHPMailer;
use PHPMailer\PHPMailer\SMTP;
use PHPMailer\PHPMailer\Exception;
use function Hestiacp\quoteshellarg\quoteshellarg;

try {
	require_once "vendor/autoload.php";
} catch (Throwable $ex) {
	$errstr =
		"Unable to load required libraries. Please run v-add-sys-dependencies in command line. Error: " .
		$ex->getMessage();
	trigger_error($errstr);
	echo $errstr;
	exit(1);
}

define("HESTIA_DIR_BIN", "/usr/local/hestia/bin/");
define("HESTIA_CMD", "/usr/bin/sudo /usr/local/hestia/bin/");
define("DEFAULT_PHP_VERSION", "php-" . exec('php -r "echo substr(phpversion(),0,3);"'));

// Load Hestia Config directly
load_hestia_config();
require_once dirname(__FILE__) . "/prevent_csrf.php";
require_once dirname(__FILE__) . "/helpers.php";
$root_directory = dirname(__FILE__) . "/../../";

function destroy_sessions() {
	unset($_SESSION);
	session_unset();
	session_destroy();
	session_start();
}

$i = 0;

// Saving user IPs to the session for preventing session hijacking
$user_combined_ip = get_real_user_ip();

if (!isset($_SESSION["user_combined_ip"])) {
	$_SESSION["user_combined_ip"] = $user_combined_ip;
}

// Checking user to use session from the same IP he has been logged in
if (
	$_SESSION["user_combined_ip"] != $user_combined_ip &&
	isset($_SESSION["user"]) &&
	$_SESSION["DISABLE_IP_CHECK"] != "yes"
) {
	$v_user = quoteshellarg($_SESSION["user"]);
	$v_session_id = quoteshellarg($_SESSION["token"]);
	exec(HESTIA_CMD . "v-log-user-logout " . $v_user . " " . $v_session_id, $output, $return_var);
	destroy_sessions();
	header("Location: /login/");
	exit();
}

// Check system settings
if (!isset($_SESSION["VERSION"]) && !defined("NO_AUTH_REQUIRED")) {
	destroy_sessions();
	header("Location: /login/");
	exit();
}

// Check user session
if (!isset($_SESSION["user"]) && !defined("NO_AUTH_REQUIRED")) {
	destroy_sessions();
	header("Location: /login/");
	exit();
}

if (isset($_SESSION["user"])) {
	$user_data = get_user_data($_SESSION["user"]);
	$user_data = $user_data[$_SESSION["user"]] ?? null;

	// If the user no longer exists, destroy session and redirect to login
	if (!isset($user_data)) {
		destroy_sessions();
		header("Location: /login/");
		exit();
	}

	// Check if user is still admin; if not destroy session and redirect to login
	if (($_SESSION["userContext"] ?? "") === "admin" && $user_data["ROLE"] !== "admin") {
		destroy_sessions();
		header("Location: /login/");
		exit();
	}

	// Log out active sessions for suspended users
	if ($user_data["SUSPENDED"] === "yes" && $_SESSION["POLICY_USER_VIEW_SUSPENDED"] !== "yes") {
		destroy_sessions();
		$_SESSION["error_msg"] = _("You are logged out, please log in again.");
		header("Location: /login/");
		exit();
	}

	$_SESSION["login_shell"] = $user_data["SHELL"];
	$_SESSION["role"] = $user_data["ROLE"];

	// When impersonating, reflect the looked user's shell/role
	if (!empty($_SESSION["look"])) {
		$look_user_data = get_user_data($_SESSION["look"]);
		$look_user_data = $look_user_data[$_SESSION["look"]] ?? null;
		if (isset($look_user_data)) {
			$_SESSION["login_shell"] = $look_user_data["SHELL"];
			$_SESSION["role"] = $look_user_data["ROLE"];
		}
	}
}

// Generate CSRF Token and set user shell variable
if (isset($_SESSION["user"])) {
	if (!isset($_SESSION["token"])) {
		$token = bin2hex(random_bytes(16));
		$_SESSION["token"] = $token;
	}
	$username = $_SESSION["user"];
	if (!empty($_SESSION["look"])) {
		$username = $_SESSION["look"];
	}
}

if ($_SESSION["RELEASE_BRANCH"] == "release" && $_SESSION["DEBUG_MODE"] == "false") {
	define("JS_LATEST_UPDATE", "v=" . $_SESSION["VERSION"]);
} else {
	define("JS_LATEST_UPDATE", "r=" . time());
}

if (!defined("NO_AUTH_REQUIRED")) {
	if (empty($_SESSION["LAST_ACTIVITY"]) || empty($_SESSION["INACTIVE_SESSION_TIMEOUT"])) {
		destroy_sessions();
		header("Location: /login/");
		exit();
	} elseif ($_SESSION["INACTIVE_SESSION_TIMEOUT"] * 60 + $_SESSION["LAST_ACTIVITY"] < time()) {
		$v_user = quoteshellarg($_SESSION["user"]);
		$v_session_id = quoteshellarg($_SESSION["token"]);
		exec(
			HESTIA_CMD . "v-log-user-logout " . $v_user . " " . $v_session_id,
			$output,
			$return_var,
		);
		destroy_sessions();
		header("Location: /login/");
		exit();
	} else {
		$_SESSION["LAST_ACTIVITY"] = time();
	}
}

function ipUsed() {
	[$http_host, $port] = explode(":", $_SERVER["HTTP_HOST"] . ":");
	if (filter_var($http_host, FILTER_VALIDATE_IP)) {
		return true;
	} else {
		return false;
	}
}

// An admin must not target the ROOT_USER account unless they are ROOT_USER themselves.
function is_protected_root_target(string $target): bool {
	return ($_SESSION["userContext"] ?? "") === "admin" &&
		($_SESSION["ROOT_USER"] ?? "") !== "" &&
		$target === htmlentities($_SESSION["ROOT_USER"]) &&
		($_SESSION["user"] ?? "") !== $_SESSION["ROOT_USER"];
}

if (isset($_SESSION["user"])) {
	$user = quoteshellarg($_SESSION["user"]);
	$user_plain = htmlentities($_SESSION["user"]);
}

if (isset($_SESSION["look"]) && $_SESSION["look"] != "" && $_SESSION["userContext"] === "admin") {
	$user = quoteshellarg($_SESSION["look"]);
	$user_plain = htmlentities($_SESSION["look"]);
}
if (empty($user_plain)) {
	$user_plain = "";
}
if (!isset($_SESSION["look"])) {
	$_SESSION["look"] = "";
}

require_once dirname(__FILE__) . "/i18n.php";

$read_only = false;
//accessing main.php via CLI doesn't set $_SESSION["userContext"], so we need to check if it's set before including policies.php
if (isset($_SESSION["userContext"])) {
	require_once dirname(__FILE__) . "/policies.php";
}

// Central guard: a read-only session (suspended user, or an admin impersonating a protected
// ROOT_USER) must never change state. Individual pages also check $read_only, but this makes
// sure a page that forgets the check cannot be abused via a crafted request. GET prefixes are
// listed because those endpoints act on GET with a token in the query string.
$request_path = parse_url($_SERVER["REQUEST_URI"] ?? "/", PHP_URL_PATH) ?: "/";
$request_method = $_SERVER["REQUEST_METHOD"] ?? "";
$is_mutating_request =
	($request_method === "POST" && $request_path !== "/list/rrd/ajax.php") ||
	($request_method === "GET" &&
		($request_path === "/add/cron/autoupdate/" ||
			str_starts_with($request_path, "/delete/") ||
			str_starts_with($request_path, "/start/") ||
			str_starts_with($request_path, "/stop/") ||
			str_starts_with($request_path, "/restart/") ||
			str_starts_with($request_path, "/update/") ||
			str_starts_with($request_path, "/copy/") ||
			str_starts_with($request_path, "/move/") ||
			str_starts_with($request_path, "/suspend/") ||
			str_starts_with($request_path, "/unsuspend/")));
if ($read_only === true && $is_mutating_request) {
	$_SESSION["error_msg"] = _("This action is not allowed in read-only mode.");
	header("Location: /", true, 303);
	exit();
}
unset($request_path, $request_method, $is_mutating_request);

function check_error($return_var) {
	if ($return_var > 0) {
		header("Location: /error/");
		exit();
	}
}

function check_return_code($return_var, $output) {
	if ($return_var != 0) {
		$error = implode("<br>", $output);
		if (empty($error)) {
			$error = sprintf(_("Error code: %s"), $return_var);
		}

		// Add backtrace if debug mode is activated to find out the cause
		if ($_SESSION["DEBUG_MODE"] == "true") {
			$error .= " | DEBUG BACKTRACE: " . var_export(debug_backtrace(), true);
		}

		$_SESSION["error_msg"] = $error;
	}
}
function check_return_code_redirect($return_var, $output, $location) {
	if ($return_var != 0) {
		$error = implode("<br>", $output);
		if (empty($error)) {
			$error = sprintf(_("Error code: %s"), $return_var);
		}
		$_SESSION["error_msg"] = $error;
		header("Location:" . $location);
		exit();
	}
}

function render_page($user, $TAB, $page) {
	$__template_dir = dirname(__DIR__) . "/templates/";

	// Extract global variables
	// I think those variables should be passed via arguments
	extract($GLOBALS, EXTR_SKIP);

	// Header
	include $__template_dir . "header.php";

	// Panel
	$panel = top_panel(empty($_SESSION["look"]) ? $_SESSION["user"] : $_SESSION["look"], $TAB);

	// Body
	include $__template_dir . "pages/" . $page . ".php";

	// Footer
	include $__template_dir . "footer.php";
}

// Match $_SESSION['token'] against $_GET['token'] or $_POST['token']
// Usage: verify_csrf($_POST) or verify_csrf($_GET); Use verify_csrf($_POST,true) to return on failure instead of redirect
function verify_csrf($method, $return = false) {
	if (
		$method["token"] !== $_SESSION["token"] ||
		empty($method["token"]) ||
		empty($_SESSION["token"])
	) {
		if ($return === true) {
			return false;
		} else {
			header("Location: /login/");
			die();
		}
	} else {
		return true;
	}
}

function show_alert_message($data) {
	$msgIcon = "";
	$msgText = "";
	$msgClass = "";
	if (!empty($data["error_msg"])) {
		$msgIcon = "fa-circle-exclamation";
		$msgText = htmlentities($data["error_msg"]);
		$msgClass = "inline-alert-danger";
	} elseif (!empty($data["ok_msg"])) {
		$msgIcon = "fa-circle-check";
		$msgText = $data["ok_msg"];
		$msgClass = "inline-alert-success";
	}

	if (!empty($msgText)) {
		printf(
			'<div class="inline-alert %s u-mb20" role="alert"><i class="fas %s"></i><p>%s</p></div>',
			$msgClass,
			$msgIcon,
			$msgText,
		);
	}
}

function get_user_data($user) {
	static $cache = [];
	if (array_key_exists($user, $cache)) {
		return $cache[$user];
	}

	$command = HESTIA_CMD . "v-list-user " . quoteshellarg($user) . " 'json'";
	exec($command, $output, $return_var);
	if ($return_var > 0) {
		destroy_sessions();
		$_SESSION["error_msg"] = _("You are logged out, please log in again.");
		header("Location: /login/");
		exit();
	}
	$data = json_decode(implode("", $output), true);
	unset($output);

	$cache[$user] = $data;
	return $data;
}

function top_panel($user, $TAB) {
	$panel = get_user_data($user);
	// Load user's selected theme and do not change it when impersonting user
	if (isset($panel[$user]["THEME"]) && !isset($_SESSION["look"])) {
		$_SESSION["userTheme"] = $panel[$user]["THEME"];
	}

	// Unset userTheme override variable if POLICY_USER_CHANGE_THEME is set to no
	if ($_SESSION["POLICY_USER_CHANGE_THEME"] === "no") {
		unset($_SESSION["userTheme"]);
	}

	// Set preferred sort order
	if (!isset($_SESSION["look"])) {
		$_SESSION["userSortOrder"] = $panel[$user]["PREF_UI_SORT"];
	}

	// Set home location URLs
	if ($_SESSION["userContext"] === "admin" && empty($_SESSION["look"])) {
		// Display users list for administrators unless they are impersonating a user account
		$home_url = "/list/user/";
	} else {
		// Set home location URL based on available package features from account
		if ($panel[$user]["WEB_DOMAINS"] != "0") {
			$home_url = "/list/web/";
		} elseif ($panel[$user]["DNS_DOMAINS"] != "0") {
			$home_url = "/list/dns/";
		} elseif ($panel[$user]["MAIL_DOMAINS"] != "0") {
			$home_url = "/list/mail/";
		} elseif ($panel[$user]["DATABASES"] != "0") {
			$home_url = "/list/db/";
		} elseif ($panel[$user]["CRON_JOBS"] != "0") {
			$home_url = "/list/cron/";
		} elseif ($panel[$user]["BACKUPS"] != "0") {
			$home_url = "/list/backups/";
		}
	}

	include dirname(__FILE__) . "/../templates/includes/panel.php";
	return $panel;
}

function translate_date($date) {
	$date = new DateTime($date);
	return $date->format("d") . " " . _($date->format("M")) . " " . $date->format("Y");
}

function convert_datetime($date, $format = "Y-m-d H:i:s") {
	$date = new DateTime($date);
	return $date->format($format);
}

function humanize_time($usage) {
	if ($usage >= 60) {
		$usage = round($usage / 60);
		if ($usage >= 24) {
			$usage = round($usage / 24);
			return sprintf(ngettext("%d day", "%d days", $usage), $usage);
		} else {
			return sprintf(ngettext("%d hour", "%d hours", $usage), $usage);
		}
	} else {
		$usage = round($usage);
		return sprintf(ngettext("%d minute", "%d minutes", $usage), $usage);
	}
}

function humanize_usage_size($usage, $round = 2) {
	if ($usage == "unlimited") {
		return "∞";
	}
	if ($usage < 1) {
		$usage = "0";
	}
	$display_usage = $usage;
	if ($usage > 1024) {
		$usage = $usage / 1024;
		if ($usage > 1024) {
			$usage = $usage / 1024;
			if ($usage > 1024) {
				$usage = $usage / 1024;
				$display_usage = number_format($usage, $round);
			} else {
				if ($usage > 999) {
					$usage = $usage / 1024;
				}
				$display_usage = number_format($usage, $round);
			}
		} else {
			if ($usage > 999) {
				$usage = $usage / 1024;
			}
			$display_usage = number_format($usage, $round);
		}
	} else {
		if ($usage > 999) {
			$usage = $usage / 1024;
		}
		$display_usage = number_format($usage, $round);
	}
	return $display_usage;
}

function humanize_usage_measure($usage) {
	if ($usage == "unlimited") {
		return;
	}

	$measure = "kb";
	if ($usage > 1024) {
		$usage = $usage / 1024;
		if ($usage > 1024) {
			$usage = $usage / 1024;
			$measure = $usage < 1024 ? "tb" : "pb";
			if ($usage > 999) {
				$usage = $usage / 1024;
				$measure = "pb";
			}
		} else {
			$measure = $usage < 1024 ? "gb" : "tb";
			if ($usage > 999) {
				$usage = $usage / 1024;
				$measure = "tb";
			}
		}
	} else {
		$measure = $usage < 1024 ? "mb" : "gb";
		if ($usage > 999) {
			$measure = "gb";
		}
	}
	return $measure;
}

function get_percentage($used, $total) {
	if ($total === "unlimited") {
		//return 0 if unlimited
		return 0;
	}
	if (!isset($total)) {
		$total = 0;
	}
	if (!isset($used)) {
		$used = 0;
	}
	if ($total == 0) {
		$percent = 0;
	} else {
		$percent = $used / $total;
		$percent = $percent * 100;
		$percent = number_format($percent, 0, "", "");
		if ($percent < 0) {
			$percent = 0;
		} elseif ($percent > 100) {
			$percent = 100;
		}
	}
	return $percent;
}

function send_email($to, $subject, $mailtext, $from, $from_name, $to_name = "") {
	$mail = new PHPMailer();

	if (isset($_SESSION["USE_SERVER_SMTP"]) && $_SESSION["USE_SERVER_SMTP"] == "true") {
		if (!empty($_SESSION["SERVER_SMTP_ADDR"]) && $_SESSION["SERVER_SMTP_ADDR"] != "") {
			if (filter_var($_SESSION["SERVER_SMTP_ADDR"], FILTER_VALIDATE_EMAIL)) {
				$from = $_SESSION["SERVER_SMTP_ADDR"];
			}
		}

		$mail->IsSMTP();
		$mail->Mailer = "smtp";
		$mail->SMTPDebug = 0;
		$mail->SMTPAuth = true;
		$mail->SMTPSecure = $_SESSION["SERVER_SMTP_SECURITY"];
		$mail->Port = $_SESSION["SERVER_SMTP_PORT"];
		$mail->Host = $_SESSION["SERVER_SMTP_HOST"];
		$mail->Username = $_SESSION["SERVER_SMTP_USER"];
		$mail->Password = $_SESSION["SERVER_SMTP_PASSWD"];
	}

	$mail->IsHTML(true);
	$mail->ClearReplyTos();
	if (empty($to_name)) {
		$mail->AddAddress($to);
	} else {
		$mail->AddAddress($to, $to_name);
	}
	$mail->SetFrom($from, $from_name);

	$mail->CharSet = "utf-8";
	$mail->Subject = $subject;
	$content = nl2br($mailtext);
	// Optional layout around every e-mail: data/templates/email/[language/]layout.html,
	// with {{content}} where the message goes. A template that is already a whole
	// HTML page is sent as it is.
	if (stripos($mailtext, "<html") === false) {
		$layout = get_email_template("layout", $_SESSION["language"] ?? "");
		if (!empty($layout) && str_contains($layout, "{{content}}")) {
			$content = translate_email($layout, [
				"subject" => htmlentities(trim($subject)),
				"appname" => htmlentities($_SESSION["APP_NAME"] ?? ""),
				"hostname" => htmlentities(get_hostname()),
				"content" => $content,
			]);
		}
	}
	$mail->MsgHTML($content);
	$mail->Send();
}

function list_timezones() {
	foreach (
		["AKST", "AKDT", "PST", "PDT", "MST", "MDT", "CST", "CDT", "EST", "EDT", "AST", "ADT"]
		as $timezone
	) {
		$tz = new DateTimeZone($timezone);
		$timezone_offsets[$timezone] = $tz->getOffset(new DateTime());
	}

	foreach (DateTimeZone::listIdentifiers() as $timezone) {
		$tz = new DateTimeZone($timezone);
		$timezone_offsets[$timezone] = $tz->getOffset(new DateTime());
	}

	foreach ($timezone_offsets as $timezone => $offset) {
		$offset_prefix = $offset < 0 ? "-" : "+";
		$offset_formatted = gmdate("H:i", abs($offset));
		$pretty_offset = "UTC{$offset_prefix}{$offset_formatted}";
		$c = new DateTime(gmdate("Y-M-d H:i:s"), new DateTimeZone("UTC"));
		$c->setTimezone(new DateTimeZone($timezone));
		$current_time = $c->format("H:i:s");
		$timezone_list[$timezone] = "$timezone [ $current_time ] {$pretty_offset}";
		#$timezone_list[$timezone] = "$timezone ${pretty_offset}";
	}
	return $timezone_list;
}

/**
 * A function that tells is it MySQL installed on the system, or it is MariaDB.
 *
 * Explanation:
 * $_SESSION['DB_SYSTEM'] has 'mysql' value even if MariaDB is installed, so you can't figure out is it really MySQL or it's MariaDB.
 * So, this function will make it clear.
 *
 * If MySQL is installed, function will return 'mysql' as a string.
 * If MariaDB is installed, function will return 'mariadb' as a string.
 *
 * Hint: if you want to check if PostgreSQL is installed - check value of $_SESSION['DB_SYSTEM']
 *
 * @return string
 */
function is_it_mysql_or_mariadb() {
	exec(HESTIA_CMD . "v-list-sys-services json", $output, $return_var);
	$data = json_decode(implode("", $output), true);
	unset($output);
	$mysqltype = "mysql";
	if (isset($data["mariadb"])) {
		$mysqltype = "mariadb";
	}
	return $mysqltype;
}

function load_hestia_config() {
	// Check system configuration
	exec(HESTIA_CMD . "v-list-sys-config json", $output, $return_var);
	$data = json_decode(implode("", $output), true);
	$sys_arr = $data["config"];
	foreach ($sys_arr as $key => $value) {
		$_SESSION[$key] = $value;
	}
}

/**
 * Returns the list of all web domains from all users grouped by Backend Template used and owner
 *
 * @return array
 */
function backendtpl_with_webdomains() {
	exec(HESTIA_CMD . "v-list-web-domain-backendtpl-all json", $output, $return_var);
	$entries = json_decode(implode("", $output), true);
	unset($output);

	$backend_list = [];
	foreach ($entries as $entry) {
		$backend = $entry["backend"];
		$user = $entry["user"];
		$domain = $entry["domain"];
		$backend_list[$backend][$user][] = $domain;

		// Also count custom backend template names like YOURNAME-PHP-8_4 under PHP-8_4
		if (preg_match('/(PHP-\d+_\d+)$/', $backend, $m)) {
			// Avoid duplicates when backend already is the base template
			if ($backend !== $m[1]) {
				$backend_list[$m[1]][$user][] = $domain;
			}
		}
	}
	return $backend_list;
}
/**
 * Check if password is valid
 *
 * @return int; 1 / 0
 */
function validate_password($password) {
	return preg_match('/^(?=.*[a-z])(?=.*[A-Z])(?=.*\d)(.){8,}$/', $password);
}

/**
 * Webmail address of a mail domain, or "" when webmail is off for it
 *
 * @param array $mail_domain one domain from v-list-mail-domain json
 * @return string
 */
function get_mail_domain_webmail_url($mail_domain) {
	if (empty($mail_domain["WEBMAIL"]) || $mail_domain["WEBMAIL"] === "disabled") {
		return "";
	}
	$scheme = ($mail_domain["SSL"] ?? "") === "yes" ? "https://" : "http://";
	return $scheme . $mail_domain["WEBMAIL_ALIAS"];
}

/**
 * ACME certificate authorities (v-list-sys-acme-ca), keyed by CA id. With
 * $user, ALLOWED and READY are those of that user.
 *
 * @param string $user plain or shell-quoted user name, "" for server values
 * @return array
 */
function acme_ca_list($user = "") {
	static $lists = [];
	$user = trim($user, "'");
	if (!isset($lists[$user])) {
		$cmd = HESTIA_CMD . "v-list-sys-acme-ca json";
		if ($user !== "") {
			$cmd .= " " . quoteshellarg($user);
		}
		exec($cmd, $output, $return_var);
		$list = $return_var == 0 ? json_decode(implode("", $output), true) : [];
		$lists[$user] = is_array($list) ? $list : [];
	}
	return $lists[$user];
}

/**
 * CAs a user can pick for a domain: enabled ones the user may use and has
 * EAB credentials for, plus the CA the domain uses now. An empty key stands
 * for the server default.
 *
 * @param string $current CA stored on the domain (ACME_CA)
 * @param string $user owner of the domain, plain or shell-quoted
 * @return array id => name
 */
function acme_ca_choices($current = "", $user = "") {
	$choices = [];
	$default_name = "";
	foreach (acme_ca_list() as $id => $ca) {
		if ($ca["DEFAULT"] == "yes") {
			$default_name = $ca["NAME"];
		}
	}
	$choices[""] = sprintf(_("Server default (%s)"), $default_name);
	foreach (acme_ca_list($user) as $id => $ca) {
		$usable = $ca["ENABLED"] == "yes" && $ca["READY"] == "yes" && $ca["ALLOWED"] == "yes";
		if ($usable || $id === $current) {
			$choices[$id] = $ca["NAME"];
		}
	}
	return $choices;
}

/**
 * A list of users as v-change-sys-acme-ca stores it: sorted, unique, comma
 * separated. "-" (no user) is kept.
 */
function acme_normalize_users($users) {
	$users = trim($users);
	if ($users === "-") {
		return "-";
	}
	$list = array_unique(preg_split("/[\\s,]+/", $users, -1, PREG_SPLIT_NO_EMPTY));
	sort($list, SORT_STRING);
	return implode(",", $list);
}

/**
 * Validated CA from the form: an id from acme_ca_choices(). "Server default"
 * ("") is returned as the id of the default CA: v-add-acme-domain stores that
 * id on the domain, so comparing it with ACME_CA doesn't see a change (and
 * request a new certificate) when the domain already uses the default CA.
 */
function acme_ca_from_post($current = "", $user = "") {
	$ca = trim($_POST["v_acme_ca"] ?? $current);
	if (!array_key_exists($ca, acme_ca_choices($current, $user))) {
		$ca = $current;
	}
	return $ca === "" ? acme_default_ca() : $ca;
}

/**
 * Id of the server default CA
 */
function acme_default_ca() {
	foreach (acme_ca_list() as $id => $ca) {
		if ($ca["DEFAULT"] == "yes") {
			return $id;
		}
	}
	return "letsencrypt";
}

/**
 * Display name of a CA; "" means the server default
 */
function acme_ca_name($id = "") {
	if ($id === "") {
		$id = acme_default_ca();
	}
	$list = acme_ca_list();
	return !empty($list[$id]["NAME"]) ? $list[$id]["NAME"] : "Let's Encrypt";
}

/**
 * Notices for the CAs in $choices that validate domains in advance with a
 * DNS record (DCV_NAME / DCV_TYPE / DCV_VALUE)
 *
 * @param array $choices from acme_ca_choices(); "" is the server default
 * @param string $user owner of the domain, plain or shell-quoted: the value
 *   of the user's own account replaces the one of the CA
 * @return array CA id => notice
 */
function acme_dcv_notices($choices, $user = "") {
	$list = acme_ca_list($user);
	$notices = [];
	foreach (array_keys($choices) as $id) {
		$id = $id === "" ? acme_default_ca() : $id;
		$ca = $list[$id] ?? [];
		if (!empty($ca["USER_DCV_VALUE"])) {
			$ca["DCV_NAME"] = $ca["DCV_NAME"] ?: "_dnsauth";
			$ca["DCV_VALUE"] = $ca["USER_DCV_VALUE"];
		}
		if (empty($ca["DCV_NAME"]) || empty($ca["DCV_VALUE"]) || isset($notices[$id])) {
			continue;
		}
		$notices[$id] = sprintf(
			_(
				"%s validates domains in advance. Make sure the DNS record \"%s\" exists. Hestia adds it when the DNS zone is hosted on this server.",
			),
			$ca["NAME"],
			$ca["DCV_NAME"] . " " . ($ca["DCV_TYPE"] ?: "CNAME") . " " . $ca["DCV_VALUE"],
		);
	}
	return $notices;
}

/**
 * CA a domain uses now: its ACME_CA, or Let's Encrypt for certificates from
 * Hestia 1.10 and older (LETSENCRYPT=yes without ACME_CA), or "" when the
 * domain has no ACME certificate
 */
function acme_domain_ca($stored, $letsencrypt) {
	if (!empty($stored)) {
		return $stored;
	}
	if ($letsencrypt == "yes") {
		return acme_default_ca() == "letsencrypt-staging" ? "letsencrypt-staging" : "letsencrypt";
	}
	return "";
}

/**
 * Command that requests a certificate with v-add-acme-domain. $ca "" means
 * the server default. $user must already be shell-quoted, as it is in the
 * edit pages.
 */
function acme_issue_command($user, $domain, $aliases, $mail, $key_algo, $ca) {
	return HESTIA_CMD .
		"v-add-acme-domain " .
		$user .
		" " .
		quoteshellarg($domain) .
		" " .
		quoteshellarg($aliases) .
		" " .
		quoteshellarg($mail) .
		" " .
		quoteshellarg($key_algo) .
		" " .
		quoteshellarg($ca === "" ? acme_default_ca() : $ca);
}

function unset_alerts() {
	if (!empty($_SESSION["unset_alerts"])) {
		if (!empty($_SESSION["error_msg"])) {
			unset($_SESSION["error_msg"]);
		}
		if (!empty($_SESSION["ok_msg"])) {
			unset($_SESSION["ok_msg"]);
		}
		unset($_SESSION["unset_alerts"]);
	}
}
register_shutdown_function("unset_alerts");
