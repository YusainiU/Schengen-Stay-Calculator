#!/usr/bin/env bash
# SimplyDigital Laravel Permission Check v1.0 — diagnostic, no permission changes.
set -euo pipefail

if [[ ${1:-} == --help ]]; then
    printf 'Usage: %s [application-root] [web-user]\n' "${0##*/}"
    exit 0
fi
if (( $# > 2 || EUID == 0 )); then
    echo "Run as the non-root deployment user; see --help." >&2
    exit 2
fi
app=${1:-$PWD}
web_user=${2:-www-data}
if ! cd -- "$app" || [[ ! -f artisan || ! -f composer.json ]]; then
    echo "FAIL: Not a Laravel application root." >&2
    exit 2
fi
if ! web_uid=$(id -u -- "$web_user") || [[ $web_uid == 0 || $web_uid == "$EUID" ]]; then
    echo "FAIL: Use a distinct, non-root PHP-FPM user." >&2
    exit 2
fi
if ! sudo -u "$web_user" -- true; then
    echo "FAIL: Cannot inspect under the web identity." >&2
    exit 2
fi

web() { sudo -u "$web_user" -- "$@"; }
failures=0
fail() { printf 'FAIL: %s\n' "$*"; failures=$((failures+1)); }
section() { printf '\n=== %s ===\n' "$1"; }

printf '%s\n' '============================================' \
    ' SimplyDigital Laravel Permission Check v1.0' \
    '============================================'
printf 'Application: %s\nDeployment user: %s\nWeb user: %s\nUmask: %s\n' \
    "$(pwd -P)" "$(id -un)" "$web_user" "$(umask)"

section "REQUIRED FILES"
for f in public/index.php composer.json composer.lock vendor/autoload.php vendor/composer/autoload_real.php; do
    if web test -f "$f" && web test -r "$f"; then
        printf 'PASS: %s readable\n' "$f"
    else
        fail "$f missing or not readable"
    fi
done

# Capture the full traversal and its exit status. An incomplete walk is not a pass.
scan_vendor() {
    local label=$1 output
    shift
    if output=$(web find -P vendor -xdev "$@" -print 2>&1); then
        if [[ -n $output ]]; then
            printf '%s\n' "$output"
            fail "$label"
        else
            printf 'PASS: %s — none reported.\n' "$label"
        fi
    else
        printf '%s\n' "$output"
        fail "$label — traversal incomplete"
    fi
}
section "VENDOR PERMISSIONS"
scan_vendor "Inaccessible vendor entries" \
    \( -type f ! -readable -o -type d \( ! -readable -o ! -executable \) \)
if links=$(web find -P vendor -xdev -type l -print 2>&1); then
    if [[ -n $links ]]; then
        printf 'WARNING: Symbolic links need separate target review:\n%s\n' "$links"
    fi
else
    fail "Symbolic link inspection incomplete"
fi

section "LARAVEL BOOTSTRAP CACHE"
if ! web test -r bootstrap/cache || ! web test -x bootstrap/cache; then
    fail "bootstrap/cache inaccessible"
fi
shopt -s nullglob
cache_files=(bootstrap/cache/*.php)
if (( ${#cache_files[@]} == 0 )); then
    echo "WARNING: No PHP cache files found; review deployment cache policy."
fi
for f in "${cache_files[@]}"; do
    if web test -f "$f" && web test -r "$f"; then
        printf 'PASS: %s readable\n' "$f"
    else
        fail "$f missing or not readable"
    fi
done

section "UNSAFE WEB WRITE ACCESS"
scan_vendor "Web-writable vendor entries" \( -type f -o -type d \) -writable
for f in . bootstrap bootstrap/cache composer.json composer.lock "${cache_files[@]}"; do
    if web test -w "$f"; then
        fail "Web identity can write $f"
    fi
done

section "GENERIC COMPOSER AUTOLOAD CHECK"
# Autoload initialization executes Composer autoload-files code. Trusted releases only.
if autoload_output=$(web php <<'PHP' 2>&1
<?php
$errors = 0;
$warnings = 0;
$mapped = 0;
$directories = 0;
$files = 0;
function checkFile(string $label, string $path): void {
    global $errors;
    if (!is_file($path) || !is_readable($path)) {
        echo "FAIL: $label -> $path\n";
        ++$errors;
    }
}
function checkDir(string $path): void {
    global $errors, $warnings, $directories;
    ++$directories;
    if (!is_dir($path)) {
        echo "WARNING: Directory absent or inaccessible: $path\n";
        ++$warnings;
    } elseif (!is_readable($path) || !is_executable($path)) {
        echo "FAIL: Directory inaccessible: $path\n";
        ++$errors;
    }
}
try {
    $loader = require getcwd().'/vendor/autoload.php';
    if (!$loader instanceof \Composer\Autoload\ClassLoader) {
        throw new \RuntimeException('Composer ClassLoader not returned');
    }
    echo "PASS: Composer autoloader initialized.\n";
    echo "\n=== CLASS MAP FILES ===\n";
    foreach ($loader->getClassMap() as $class => $path) {
        ++$mapped;
        checkFile($class, $path);
    }
    echo "\n=== AUTOLOAD DIRECTORIES ===\n";
    $roots = [];
    foreach ([$loader->getPrefixesPsr4(), $loader->getPrefixes()] as $prefixes) {
        foreach ($prefixes as $paths) {
            foreach ($paths as $path) {
                $roots[$path] = true;
            }
        }
    }
    foreach (array_merge($loader->getFallbackDirsPsr4(), $loader->getFallbackDirs()) as $path) {
        $roots[$path] = true;
    }
    foreach (array_keys($roots) as $path) {
        checkDir($path);
    }
    echo "\n=== AUTOLOAD FILES ===\n";
    $manifest = getcwd().'/vendor/composer/autoload_files.php';
    if (file_exists($manifest)) {
        checkFile('autoload_files.php', $manifest);
        foreach (require $manifest as $path) {
            ++$files;
            checkFile('Autoload file', $path);
        }
    }
    echo "\n=== AUTOLOAD SUMMARY ===\n";
    echo "Mapped files checked: $mapped\nDirectories checked: $directories\nAutoload files checked: $files\nErrors: $errors\nWarnings: $warnings\n";
    if ($errors) {
        echo "FAIL: Autoload permission or file problems detected.\n";
        exit(1);
    }
    echo "PASS: Checked Composer autoload mappings.\n";
} catch (\Throwable $e) {
    fwrite(STDERR, "FAIL: Composer autoload inspection could not complete (" . get_class($e) . "). Review private PHP diagnostics.\n");
    exit(1);
}
PHP
); then
    printf '%s\n' "$autoload_output"
    if ! grep -Fxq "PASS: Checked Composer autoload mappings." <<< "$autoload_output"; then
        fail "Generic Composer autoload verification incomplete"
    fi
else
    printf '%s\n' "$autoload_output"
    fail "Generic Composer autoload verification"
fi

printf '\n=== RESULT ===\n'
if (( failures > 0 )); then
    printf 'FAIL: %d checks failed. Investigate before proceeding.\n' "$failures"
    exit 1
fi
echo "PASS: Inspected checks passed. Review warnings and independently verify PHP-FPM and served application health."
