<?php
/**
 * Finds conflicts in the http level nginx directives of a web domain that
 * "nginx -t" does not report. Runs as root from func/directives.sh only, it is
 * not reachable through the web server.
 *
 * nginx_directives.php DUMP FILE OLD_FILE
 *   DUMP      output of "nginx -T", which includes the new directives
 *   FILE      path of the new directives in DUMP
 *   OLD_FILE  the directives that nginx is running with
 *
 * - A variable that map, geo or split_clients defines twice: the last one that is
 *   loaded wins, so a domain would use the values of another one.
 * - A shared memory zone that keeps its name with another key: nginx refuses to
 *   reload, and keeps doing so for every later change until it is restarted.
 *
 * On a conflict an error is printed and the exit code is 1.
 */

if (PHP_SAPI !== "cli") {
	exit(1);
}

ini_set("memory_limit", "-1");

/** Variables, zones and includes of a config file. Variable names are case-insensitive. */
function parse_config(string $config): array {
	$found = ["variables" => [], "zones" => [], "includes" => []];
	$token =
		'/#[^\n]*|"(?:[^"\\\\]|\\\\.)*+"|\'(?:[^\'\\\\]|\\\\.)*+\'|[;{}]|(?:\\\\.|\$\{|[^\s;{\\\\])++/s';
	if (preg_match_all($token, $config, $matches) === false) {
		echo "Error: unable to parse the nginx configuration\n";
		exit(1);
	}
	$args = [];
	foreach ($matches[0] as $token) {
		if ($token[0] === "#") {
			continue;
		}
		if (!in_array($token, [";", "{", "}"], true)) {
			$args[] = trim($token, "\"'");
			continue;
		}
		$name = $args[0] ?? "";
		if ($token === "{" && in_array($name, ["map", "geo", "split_clients"], true)) {
			$found["variables"][] = strtolower(end($args));
		} elseif ($token === ";" && $name === "include") {
			$path = $args[1] ?? "";
			$found["includes"][] = str_starts_with($path, "/") ? $path : "/etc/nginx/" . $path;
		} elseif (
			$token === ";" &&
			preg_match('/^limit_(req|conn)_zone$|_cache_path$/', $name) &&
			preg_match("/ (?:keys_)?zone=([^: ]+):/", implode(" ", $args), $zone)
		) {
			$found["zones"][$zone[1]] = $args[1];
		}
		$args = [];
	}
	return $found;
}

[, $dump_file, $file, $old_file] = $argv;

$parts = preg_split(
	"/^# configuration file (.+):$/m",
	file_get_contents($dump_file),
	-1,
	PREG_SPLIT_DELIM_CAPTURE,
);
$configs = [];
for ($i = 1; $i < count($parts); $i += 2) {
	$configs[$parts[$i]] = parse_config($parts[$i + 1]);
}

// The new directives are FILE and everything it includes
$own = [];
$queue = [$file];
while ($queue) {
	$path = array_pop($queue);
	if (isset($own[$path]) || !isset($configs[$path])) {
		continue;
	}
	$own[$path] = true;
	foreach ($configs[$path]["includes"] as $pattern) {
		foreach (array_keys($configs) as $candidate) {
			if (fnmatch($pattern, $candidate, FNM_PATHNAME)) {
				$queue[] = $candidate;
			}
		}
	}
}

$errors = [];
$defined = [];
foreach ($configs as $path => $config) {
	foreach ($config["variables"] as $variable) {
		$defined[$variable][] = $path;
	}
}
foreach ($defined as $variable => $paths) {
	$others = array_filter($paths, fn($path) => !isset($own[$path]));
	if (count($paths) > 1 && count($others) < count($paths)) {
		$errors[] = $others
			? "variable $variable is already defined in " . implode(", ", array_unique($others))
			: "variable $variable is defined more than once";
	}
}

// shortcut: only zones written in the field itself, not in the files it includes
$old_zones = is_file($old_file) ? parse_config(file_get_contents($old_file))["zones"] : [];
foreach ($configs[$file]["zones"] ?? [] as $zone => $key) {
	if (isset($old_zones[$zone]) && $old_zones[$zone] !== $key) {
		$errors[] = "zone $zone is in use with $old_zones[$zone], give the zone with $key another name";
	}
}

if ($errors) {
	echo implode("\n", $errors) . "\n";
	exit(1);
}
