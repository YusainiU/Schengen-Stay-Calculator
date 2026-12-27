# Laravel deployment permission checks and repair

**SimplyDigital — reusable application maintenance guide**

Use this guide on Laravel applications deployed on Linux with Apache2 and PHP-FPM, including applications that use Laravel Security Auditor. It covers the standalone `laravel-permission-check.sh` diagnostic and `laravel-permission-repair.sh` (v1.0) repair utility.

The scripts address a common deployment failure: Composer installs packages or regenerates Laravel cache files as the deployment account, but the PHP-FPM account cannot read them. The CLI security audit and application tests may pass while the website returns HTTP 500.

They also help identify unsafe write access. A web account should be able to read the code it serves, but should not be able to modify or replace application code or protected generated files.

## 1. Which script should I use?

| Script | Purpose | Changes permissions? |
| --- | --- | --- |
| `laravel-permission-check.sh` | Inspect files, directories, effective web-account access, Composer autoload mappings and Laravel bootstrap cache files. | No |
| `laravel-permission-repair.sh` | Preview and, after approval, correct modes on explicitly selected packages, generated manifests and parent directories. | Only with `--apply`, maintenance attestation and interactive confirmation |

Run the check first. Use the repair script only when the inspection identifies a mode problem in a reviewed deployment-owned path. Run the check again after the repair.

Neither script installs or upgrades dependencies, creates an Auditor backup, repairs database records, resolves a held operation or proves that the website works. The check script initializes the normal Composer autoloader under the web identity; autoload initialization can execute Composer autoload-files PHP code. Run it only against a trusted application release.

## 2. Requirements and installation

You need:

- A supported Laravel application with `artisan`, `composer.json`, `composer.lock` and an installed `vendor/` tree.
- Bash, PHP CLI, GNU/Linux filesystem utilities, `sudo` and Python 3 at `/usr/bin/python3` for the repair utility.
- A non-root deployment owner and a distinct, non-root PHP-FPM serving account (often `www-data`).
- A trusted shared group that permits the serving account to read required deployment files without granting it write access.
- An administrator able to run narrowly scoped `sudo -u <web-user>` checks. Do not run either entire script as root.

Keep the reviewed scripts in a trusted, deployment-owned location such as `~/scripts`, not inside a public document root. If your repository contains copies under `scripts/`, install them from a trusted checkout using the following commands (review and back up any previous copies before replacing them):

```bash
mkdir -p "$HOME/scripts"

install -m 0750 scripts/laravel-permission-check.sh \
    "$HOME/scripts/laravel-permission-check.sh"

install -m 0750 scripts/laravel-permission-repair.sh \
    "$HOME/scripts/laravel-permission-repair.sh"
```

If the files are supplied separately, copy them to that directory and use `chmod 750` on those two script files. Keep them unwritable by the web account. Check the script versions before installing or replacing them. The check commands below refer to the diagnostic version with the generic Composer autoload inspection; earlier versions may instead check only a few classes.

Verify the repair utility's options:

```bash
"$HOME/scripts/laravel-permission-repair.sh" --help
```

### Choose your application and serving account

All examples below use variables. Replace the example values with the actual application root and PHP-FPM account. Do not assume every PHP-FPM pool uses the same account. Verify its configured user/group with your infrastructure administrator.

```bash
app=/var/www/my-laravel-app
web_user=www-data

cd "$app"
id
id "$web_user"
```

For example, the application root might be `/var/www/case-management`, `/var/www/blog-away` or `/var/www/legal-desk-assistance`. The scripts work independently of URL subpaths and do not require a Security Auditor dashboard.

## 3. Run the permission check

Run from the non-root deployment account, before an approved upgrade and again after installation and cache generation:

```bash
"$HOME/scripts/laravel-permission-check.sh" "$app" "$web_user"
echo "Check exit: $?"
```

The check script takes the application directory as its first positional argument and the serving account as its second positional argument (default: `www-data`). If your version is not marked executable, run it with Bash using the same arguments.

The generic version checks:

- Required application entry and Composer files.
- Readability/traversal of the inspected `vendor/` tree under the serving identity.
- Existing `bootstrap/cache/*.php` files.
- Effective write access to inspected dependencies and selected protected application paths.
- Initialization of Composer's autoloader, its class map, PSR-4/PSR-0 directories and automatically loaded files.

A nonzero result means investigate the reported findings; it is not an instruction to change every file listed. A diagnostic can be incomplete due to inaccessible directories, missing files, permissions or inability to run under the intended account.

The inspection does not follow every symlink or cross every filesystem boundary. Verify local Composer path repository targets, external web configuration caches, relevant ancestors, ACLs and the exact PHP-FPM configuration separately. A missing optional PSR directory is normally a warning, not a reason to create the directory. Some current versions also report inaccessible development-only class mappings as failures; see Section 6.

## 4. Preview and repair identified permission problems

### A. Correct a package installed with overly restrictive permissions

Identify the *actual* changed packages from the reviewed Composer plan, lockfile diff and deployment log. Do not assume every update changes Carbon or the same packages.

For example, if the deployment upgraded `nesbot/carbon` and `symfony/translation`, preview only those package trees:

```bash
"$HOME/scripts/laravel-permission-repair.sh" "$app" \
    --web-user "$web_user" \
    --package nesbot/carbon \
    --package symfony/translation
```

Replace these example names with the actual affected ordinary distribution packages. Repeat `--package vendor/package` for each reviewed package. Inspect their contents and layout before selecting them; this is not an automatic scan-and-repair of the entire vendor tree. Bundle paths containing private files, special modes, symbolic links or Git metadata may need independent review rather than recursive correction.

### B. Correct generated Laravel manifests

If the web account cannot read the existing `bootstrap/cache/packages.php` or `bootstrap/cache/services.php`, preview:

```bash
"$HOME/scripts/laravel-permission-repair.sh" "$app" \
    --web-user "$web_user" \
    --bootstrap-manifests
```

This selects only those two existing regular files; absent optional manifests are skipped. It does not create files or change `bootstrap/cache/config.php`, route caches or external per-identity configuration caches. Configuration caches can contain secrets and must follow the application's separately reviewed web/maintenance cache model.

### C. Protect application parent directories

If the serving account can write to the application root, `vendor/`, `bootstrap/` or `bootstrap/cache/`, preview:

```bash
"$HOME/scripts/laravel-permission-repair.sh" "$app" \
    --web-user "$web_user" \
    --protect-parents
```

This selects the application root, `vendor`, `bootstrap`, `bootstrap/cache` and the vendor namespace parent directories of any explicitly selected packages. It does not recursively protect all application code. Review the remaining source tree and ancestors independently.

The utility requires the existing owner and group to match the deployment account and the selected serving group. For example, if `bootstrap/cache` is owned by the web account, it refuses instead of silently changing ownership. Have an administrator review the intended deployment layout, including how manifests are generated and which runtime directories genuinely need web write access. Do not grant broad source write access to fix a failed check.

### D. Review the preview

An example mode change might look like:

```text
2700 -> 2750  vendor/nesbot/carbon
0600 -> 0640  vendor/nesbot/carbon/src/Carbon/Carbon.php
0700 -> 0750  bootstrap/cache/packages.php
2775 -> 2755  bootstrap
```

The script adds necessary group read/traverse permissions, preserves existing executable bits and directory setgid where applicable, and removes group/other write access. For a regular file that already has an execute bit, it can add group execute; it does not normalize every file to 0640. It preserves existing owner/other read and execute bits. Existing overly broad read access to sensitive files is a separate security review.

The default is preview mode; **there is no `--dry-run` option** in repair v1.0. A preview can exit nonzero with a `BLOCK` or `STOP` message and still show proposed changes. Do not bypass that refusal: inspect the stated condition. Exit 0 from a preview only means the scoped plan could be prepared, not that the existing files are already repaired.

### E. Apply only after approval

Before applying:

1. Verify the intended application, approved release, exact targets and serving group.
2. Retain a verified independent release/database backup and the current ownership and modes where needed.
3. Hold traffic using the host's approved maintenance procedure; stop competing deployments, queue consumers and other writers. Laravel maintenance mode alone does not establish quiescence.
4. If using Security Auditor, settle queued/running/interrupted operations and inspect unresolved history, locks and recovery evidence first. Do not change original dependency permissions while evidence is held for review.
5. Review the preview and any unselected writable ancestors. Never use the confirmation flags to bypass a failed preflight.

Repeat the *same* selected options with the apply flags. For example:

```bash
"$HOME/scripts/laravel-permission-repair.sh" "$app" \
    --web-user "$web_user" \
    --package nesbot/carbon \
    --package symfony/translation \
    --bootstrap-manifests \
    --apply --confirm-quiesced
```

If the earlier reviewed preview also required `--protect-parents`, include that option. The command recomputes the plan; compare the displayed changes with the approved preview, and do not confirm if unexpected changes appear.

When prompted, type `REPAIR` only after reviewing the plan:

```text
Type REPAIR to apply exactly the displayed changes:
```

The tool uses the deployment account to change modes; it never elevates chmod to root. It performs effective serving-account checks with `sudo -u`. The `--confirm-quiesced` flag is your attestation, not proof of an external traffic hold, backup verification or settled database history. The conventional Auditor pending recovery marker is checked, but other recovery locations and history must be reviewed independently.

The utility refuses unexpected owner/group, symlinks or noncanonical paths, multiple hard links, cross-filesystem entries, extended/default POSIX ACLs, known credential-like files and unexpected special modes in selected targets. A package with such entries needs separate administrative review. It does not automatically change ownership or ACLs. It is not an atomic rollback utility: if an apply stops after some mode changes, keep traffic held, inspect the output and prepare a fresh plan. Do not blindly retry or reopen traffic.

### Repair option reference

| Option | Purpose |
| --- | --- |
| Application directory (required positional argument) | Select the real Laravel application root. |
| `--web-user USER` | Select the actual serving account; default `www-data`. |
| `--group GROUP` | Select an existing trusted group; defaults to the serving account's primary group. |
| `--package VENDOR/PACKAGE` | Select a reviewed ordinary vendor package; repeat for multiple packages. |
| `--bootstrap-manifests` | Select existing package/service manifests only. |
| `--protect-parents` | Select the specified application/namespace parent directories. |
| `--apply` | Apply modes only after confirmation. Without this flag, preview. |
| `--confirm-quiesced` | Required with `--apply`; attests maintenance/backup/recovery prerequisites. |
| `--help` | Display options. |

The check script uses a positional web user; the repair script uses the named `--web-user` option.

## 5. Recommended upgrade workflow

Use the following checklist for every Composer dependency update, Laravel Security Auditor installation/upgrade and application release.

### Before

- [ ] Verify runtime Composer version and security diagnostics separately from application advisories.
- [ ] Run the permission check. Investigate existing unsafe permissions or incomplete checks.
- [ ] Record current Composer installation mode (with or without development dependencies).
- [ ] Prepare a reviewed targeted dry run and lockfile in a backed-up development or release-build checkout.
- [ ] Verify independent recovery backups and settle previous operations.
- [ ] Prepare an approved maintenance and writer-hold procedure before deploying.

### During the release build/deployment

Keep private backup/cache provisioning separate from public-serving code installation. For the common trusted group deployment model, an example is:

```bash
(
    umask 0077
    # Run reviewed private backup/provisioning commands here.
)

(
    umask 0027
    # Example for a reviewed release that intentionally excludes dev dependencies:
    composer install --no-dev --optimize-autoloader --no-interaction
)
```

These subshells ensure the restrictive private umask cannot leak into the build. The second example is for an isolated release-build checkout, not an instruction to run Composer against a live website; preserve the approved dev/no-dev mode and script/plugin policy of your application. Apply the same reviewed deployment permission policy when generating Laravel caches. A umask is not proof of final modes: extraction tools, ACLs and group inheritance may affect the result.

Typical modes (with appropriate group ownership and no conflicting ACLs):

| Purpose | Example |
| --- | --- |
| Private maintenance directories | 0700 |
| Private authentication files | 0600 |
| Approved shared read-only PHP files | 0640 |
| Approved shared read-only directories | 0750 (or 2750 for setgid) |

Never use `chmod -R 777` or indiscriminate recursive chown/chmod. Do not loosen the ACL or modes on personal credentials, `.env`, private Auditor runtime directories, backups or recovery evidence to make a website work.

### After Composer installation and all cache/discovery generation

- [ ] Run the permission check again under the intended web identity.
- [ ] Preview targeted corrections if required; apply only after approval while maintenance conditions remain intact.
- [ ] Recheck actual web cache paths and local Composer path repositories, including parent replacement permissions. Check separate maintenance caches remain private.
- [ ] Run platform checks and fresh applicable Composer/npm audits. Run application tests only in an isolated test environment that cannot access the live database.
- [ ] Verify the expected served release and representative functionality under the real web server, not merely PHP CLI. Inspect application/Apache/FPM logs. Hold normal traffic until this succeeds.

Examples of audit and platform checks in the approved context:

```bash
cd "$app"
composer check-platform-reqs
php artisan security:audit --composer
```

Run npm auditing if applicable. A clean audit or passing CLI tests does not establish that PHP-FPM can read files or that the website works. If verification fails, preserve maintenance protection and use your application's approved release recovery procedure. Do not consider the deployment accepted until the independent health check passes.

## 6. Troubleshooting common findings

### HTTP 500: permission denied / class not found

Inspect the actual file named by the exception, not just the first affected package.

```bash
cd "$app"

# Example: substitute the actual failing path from the error log.
namei -l vendor/nesbot/carbon/src/Carbon/Carbon.php
sudo -u "$web_user" test -r vendor/nesbot/carbon/src/Carbon/Carbon.php \
    && echo "PASS: readable" || echo "FAIL: not readable"
```

A failure to load `Carbon\\Carbon` or Symfony Translation can be caused by a directory lacking execute (traverse) access or a PHP file lacking read access. Correct the affected reviewed package rather than reinstalling every dependency.

After package discovery, check the two generated manifests:

```bash
for file in bootstrap/cache/packages.php bootstrap/cache/services.php; do
    if [ -f "$file" ]; then
        stat -c '%U:%G %a %n' "$file"
        sudo -u "$web_user" test -r "$file" \
            && echo "PASS: $file" || echo "FAIL: $file"
    fi
done
```

A secondary error such as `Class "view" does not exist` can indicate an incomplete Laravel bootstrap. Inspect the actual first exception and cache file access; do not assume the updated package is defective.

### Tests namespace and missing optional directories

The generic checker may report inaccessible `Tests\\...` class-map files when development dependencies were included in the Composer autoloader. Do not grant the web account read access to private tests just to make this check pass.

Review the actual installation mode and declared development mappings:

```bash
cd "$app"

php -r '
$d=json_decode(file_get_contents("vendor/composer/installed.json"),true);
echo "Development dependencies installed: ";
var_export($d["dev"] ?? null);
echo PHP_EOL;'

php -r '
$d=json_decode(file_get_contents("composer.json"),true);
echo "Production autoload:\n";
print_r($d["autoload"] ?? []);
echo "Development autoload:\n";
print_r($d["autoload-dev"] ?? []);'
```

Verify whether the mappings truly belong only to development. If production is intended to use no development dependencies, rebuild a reviewed release with that mode (the example in Section 5). Do not switch modes automatically or remove development packages on a live server to silence a warning. Do not assume every class named Tests is development-only. A missing runtime-required file is a real failure.

Missing optional PSR directories (for example, seeder/factory paths included in a development package) can be warnings. Review the actual use; do not create directories that do not belong in your release. The current checker does not reliably classify every dev-only mapping or optional directory; the repair utility deliberately does not target host application tests.

### Web identity can write protected parents

```bash
cd "$app"
stat -c '%U:%G %a %n' . vendor bootstrap bootstrap/cache
namei -l "$PWD/vendor"
namei -l "$PWD/bootstrap/cache"
```

If available, also inspect effective ACLs with `getfacl -p . vendor bootstrap bootstrap/cache`. Directory write access may allow a web account to replace a child even when that child is read-only. Review ownership and group inheritance. Use the parent preview in Section 4 only for the intended protected layout.

Laravel runtime directories for sessions, logs and compiled views can legitimately require write access. Separate that storage from protected generated manifests and configuration caches; do not blindly remove essential runtime permissions.

### Check the actual website

Use the application's real HTTPS URL from an authorized verification context that reaches the candidate while ordinary traffic is held. Replace the example URL:

```bash
curl -sS -o /dev/null -w 'HTTP status: %{http_code}\n' \
    https://example.com/my-laravel-app/
```

Expect the application's intended status or redirect (not necessarily 200). Verify representative user workflows and the actual release, not just status. If the site returns 500, correlate the time with the relevant Laravel log and Apache vhost/PHP-FPM logs:

```bash
ls -lht "$app/storage/logs"
sudo tail -n 40 /var/log/apache2/error.log
sudo journalctl -u apache2 -u php8.5-fpm --since "15 minutes ago" --no-pager
```

Replace the Apache log and PHP-FPM service name with your actual host settings. Laravel cannot always write its own exception if bootstrap fails. Keep diagnostics private and redact sensitive data; never enable public debug mode to diagnose an outage.

## 7. Integration with Composer maintenance tools

If your application uses a separate Composer maintenance script, include the permission check before update and after Composer install/package discovery/cache rebuilding, after any targeted repairs, and before declaring the release healthy. Scope private backup umasks and preserve the approved dependency installation mode. Do not run an unattended broad permission repair or treat a CLI pass as a served-site pass.

The repair utility v1.0 is interactive by design. Do not pipe confirmation into it or run it as root. Keep maintenance protection in place if a check, repair or health check fails. Record the reviewed release, changed packages, mode changes, effective-account checks and health evidence; retain these records privately.

Both utilities are separate from Laravel Security Auditor's approval, backup, execution and recovery workflow. They must not bypass unresolved recovery evidence or worker safeguards.

## 8. Scope and verification status

These are standalone deployment utilities, not framework guarantees. The repair utility v1.0 was syntax-checked and passed 17 isolated planning/mode checks, including refusal cases. Effective serving-account verification and full application acceptance still need validation on each supported deployment. The check script has been used by the operator on remote applications; its development-mapping limitations are documented above.

For each repository, place this guide at `docs/LARAVEL-PERMISSION-GUIDE.md`, or in its existing deployment documentation directory. Keep its examples generic and link it from that application's installation/upgrade guide. No additional Auditor migration or queue worker is needed merely to use these utilities.

