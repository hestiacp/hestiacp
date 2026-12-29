<?php
use function Hestiacp\quoteshellarg\quoteshellarg;

// Public endpoint for push events of GitHub, Gitea, Forgejo and GitLab:
//   /webhook/git/?domain=example.com
// The web server passes https://example.com/.well-known/git to it.
// There is no session: the signature or token of the request is checked
// against the secret of the domain. Nothing in the request but the domain is
// passed to a command, and only v-deploy-web-domain-git starts a deployment.

define("HESTIA_CMD", "/usr/bin/sudo /usr/local/hestia/bin/");
const MAX_BODY_SIZE = 8 * 1024 * 1024;

require_once dirname(__DIR__, 2) . "/inc/vendor/autoload.php";

function respond(int $code, string $message): never {
	http_response_code($code);
	header("Content-Type: text/plain; charset=utf-8");
	echo $message . "\n";
	exit();
}

if ($_SERVER["REQUEST_METHOD"] !== "POST") {
	header("Allow: POST");
	respond(405, "Only POST requests are accepted");
}

$domain = $_GET["domain"] ?? "";
$signature = $_SERVER["HTTP_X_HUB_SIGNATURE_256"] ?? "";
$token = $_SERVER["HTTP_X_GITLAB_TOKEN"] ?? "";

// Before any command is started
if (
	!is_string($domain) ||
	!preg_match("/^[\p{L}\p{N}][\p{L}\p{N}.-]{0,252}\z/u", $domain) ||
	(!preg_match("/^sha256=[0-9a-f]{64}\z/", $signature) && $token === "")
) {
	respond(401, "Invalid domain or signature");
}
$body = file_get_contents("php://input", false, null, 0, MAX_BODY_SIZE + 1);
if ($body === false || strlen($body) > MAX_BODY_SIZE) {
	respond(413, "The request is too large");
}

$git = null;
exec(HESTIA_CMD . "v-search-domain-owner " . quoteshellarg($domain) . " web", $output, $return_var);
$user = $output[0] ?? "";
unset($output);
if ($return_var == 0 && $user !== "") {
	exec(
		HESTIA_CMD .
			"v-list-web-domain-git " .
			quoteshellarg($user) .
			" " .
			quoteshellarg($domain) .
			" json",
		$output,
		$return_var,
	);
	$git = $return_var == 0 ? json_decode(implode("", $output), true)[$domain] ?? null : null;
	unset($output);
}

// The same answer whether the domain, its deployment or the signature is wrong
$secret = $git["SECRET"] ?? "";
$is_valid =
	$signature !== ""
		? hash_equals("sha256=" . hash_hmac("sha256", $body, $secret), $signature)
		: hash_equals($secret, $token);
if ($secret === "" || !$is_valid) {
	respond(401, "Invalid domain or signature");
}

$event = $_SERVER["HTTP_X_GITHUB_EVENT"] ?? ($_SERVER["HTTP_X_GITLAB_EVENT"] ?? "");
if ($event === "ping") {
	respond(200, "The webhook works");
}
if (!in_array($event, ["push", "Push Hook"], true)) {
	respond(200, "Ignored: not a push event");
}

// GitHub can send the JSON as a form field too
if (str_starts_with($_SERVER["CONTENT_TYPE"] ?? "", "application/x-www-form-urlencoded")) {
	parse_str($body, $form);
	$body = is_string($form["payload"] ?? null) ? $form["payload"] : "";
}
$payload = json_decode($body, true);
if (!is_array($payload) || !is_string($payload["ref"] ?? null)) {
	respond(400, "Invalid payload");
}
if ($payload["ref"] !== "refs/heads/" . $git["BRANCH"]) {
	respond(200, "Ignored: not the branch of the deployment");
}
// The branch was deleted
if (preg_match("/^0+\z/", (string) ($payload["after"] ?? ""))) {
	respond(200, "Ignored: the branch was deleted");
}
if ($git["MODE"] !== "auto") {
	respond(200, "Ignored: automatic deployment is off");
}

// In the background, the sender only waits some seconds for an answer.
// Refuses suspended domains and waits for a running deployment itself.
exec(
	HESTIA_CMD .
		"v-deploy-web-domain-git " .
		quoteshellarg($user) .
		" " .
		quoteshellarg($domain) .
		" > /dev/null 2>&1 &",
);
respond(202, "Deployment requested");
