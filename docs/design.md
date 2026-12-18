# DDEV Rapira Add-on — Design (Implementation)

**Source pinned to:** Rapira `v0.11.0` · DDEV `v1.25.2` (web image `ddev/ddev-webserver:v1.25.2`, Debian trixie + sury PHP)

Every "verified" claim below was measured in a container built `FROM` this DDEV web image, through real nginx in front of a real Rapira, or read out of DDEV `v1.25.2`'s own source at the cited line. A claim that depends on the Rapira version names the version it was measured on. Nothing here is recalled. Every measurement was taken on **amd64**; see the arm64 assumption.

---

## 1. Goal

`ddev add-on get FluffyDiscord/ddev-rapira` + `ddev restart` serves the project through [Rapira](https://github.com/rapira-rs/rapira) instead of php-fpm, with DDEV's nginx still in front (TLS, static files, `/phpstatus`, `/xhprof`).

| # | Acceptance criterion | Verified by |
|---|---|---|
| AC-1 | After install + restart, `https://<project>.ddev.site` is answered by Rapira, not php-fpm | IT-001: the response carries `php_sapi_name() === 'rapira'` |
| AC-2 | Works on a project with no Rapira config file at all | IT-001 installs into a project holding only `public/index.php` |
| AC-3 | Rapira runs a thread-safe build of the image's PHP with DDEV's PHP configuration, not PHP's built-in defaults: `PHP_ZTS` is true, and `memory_limit`, `max_execution_time`, `upload_max_filesize`, `post_max_size`, `sendmail_path`, `variables_order` and the extension set all match php-fpm's | IT-002 |
| AC-4 | `web_environment` values and `IS_DDEV_PROJECT` are visible in `$_ENV`, as they are under php-fpm | IT-002 |
| AC-5 | On a fresh install xdebug and xhprof are **off**, as DDEV ships them; `ddev xdebug on` and `ddev xhprof on` each take effect on the next request | IT-003. They are mutually exclusive — `enable_xhprof` runs `phpdismod blackfire xdebug` — so they are asserted one at a time |
| AC-6 | The original request path reaches the app, not nginx's rewritten `/index.php` | IT-001 asserts `REQUEST_URI` equals the requested path + query |
| AC-7 | `ddev add-on remove rapira` restores php-fpm routing and leaves the project's own files untouched | IT-004 |
| AC-8 | Re-running `ddev add-on get` on an installed project updates every add-on file, including the nginx override, and backs up the replaced one | IT-007 |
| AC-9 | Static files and the `/xhprof` UI keep being served, by nginx and php-fpm respectively | IT-001, IT-003 |
| AC-10 | With no config file the pool is one worker, not one per CPU | IT-001 counts the threads named `rapira-http-<n>` inside the one `rapira` process (Rapira's worker threads, verified on `v0.11.0`) |

## 2. Architecture

```
ddev-router ──► nginx (webserver_type: nginx-fpm)
                 ├─ static files from the docroot
                 ├─ /phpstatus, /xhprof ──fastcgi──► php-fpm (idle otherwise)
                 └─ location ~ \.php$ ──proxy_pass──► upstream 127.0.0.1:8000
                                                       rapira (web_extra_daemon)
                                                         └─ ZTS libphp (/opt/rapira-php)
                                                            + php.ini + conf.d = php-fpm's
```

Rapira embeds `libphp.so`; it is not a standalone binary, and from `v0.11` it runs only a thread-safe (ZTS) one. sury publishes non-thread-safe PHP only, so the add-on installs the release binary, compiles the image's PHP version as ZTS with the same extensions into `/opt/rapira-php` (D-3), and symlinks that build's ini paths onto php-fpm's `php.ini` and `conf.d` (D-8). The app server runs the same PHP version, the same extensions, the same ini values and the same user `.ddev/php/*.ini` overrides that `ddev php` and php-fpm use. Its workers are threads named `rapira-http-<n>` inside one `rapira` process (verified on `v0.11.0`).

## 3. Decisions

| # | Decision | Rejected alternative | Rationale |
|---|---|---|---|
| D-1 | `webserver_type: nginx-fpm`; Rapira runs as a `web_extra_daemon` behind nginx | `webserver_type: generic` (Rapira serves HTTP directly) | `generic` drops DDEV's nginx, and with it TLS, static-file serving, the `/phpstatus` container healthcheck and the `/xhprof` UI — all of which `fastcgi_pass` to php-fpm (`/etc/nginx/monitoring.conf`, `/etc/nginx/common.d/xhprof.conf`, read out of the v1.25.2 image). php-fpm stays up and idle so those keep working |
| D-2 | Binary from the GitHub release tarball, **binary only** (`--strip-components=2 <release>/bin/rapira`) | `COPY --from=ghcr.io/rapira-rs/rapira:<tag>-php<v>`; the `.deb` package | `COPY --from` cannot interpolate a build arg — BuildKit refuses with *"variable expansion is not supported for --from"* (verified). Its documented workaround is a `FROM` in a `web-build/prepend.Dockerfile.*` using a global-scope ARG, which additionally forces re-declaring DDEV's own `BASE_IMAGE` global arg (a `FROM` above it makes DDEV's `ARG BASE_IMAGE` stage-scoped and its `FROM $BASE_IMAGE` then fails with *"base name should not be blank"*, verified) — a second file coupled to DDEV's generated header, to save three lines. The `.deb` and the full tarball both install Rapira's own `libphp.so`, which D-3 replaces |
| D-3 | libphp = a thread-safe build of the image's PHP, compiled by `rapira-build-php` into `/opt/rapira-php` and symlinked over the path the binary's RUNPATH resolves | Rapira's bundled libphp; sury's PHP packages; loading sury's extension `.so`s into a ZTS libphp | Rapira `v0.11` embeds only ZTS PHP, and sury publishes PHP non-thread-safe only, so no package supplies a usable libphp. Rapira's bundled one ships a fixed extension set without `pdo_pgsql`, `pgsql`, `bcmath`, `intl`, `igbinary` or `redis` ([rapira#103](https://github.com/rapira-rs/rapira/issues/103)), and sury's extension packages can't fill the gap: PHP refuses to load a non-thread-safe module into a ZTS build. So the script compiles the exact `PHP_VERSION` that `php<v>` reports (php.net source, sha256 from php.net's release JSON), keeping CLI, php-fpm and Rapira on one patch. Every php-src extension that DDEV's image ships as its own module is built `shared` under the same name, so the `extension=` lines in fpm's `conf.d` load the ZTS copies; built in, they would load twice. The extensions sury builds in stay built in. The PECL extensions come from a pinned table (version, sha256, and the configure flags sury's builds report through `php --ri`), at the versions sury ships. The script fails the build naming every module fpm's `conf.d`, `xdebug.ini` or `xhprof.ini` loads that the build lacks, so a project's extra `php<v>-*` package surfaces at build time rather than as a startup warning on every request. Cost: the first image build compiles PHP for several minutes; Docker caches the layer afterwards |
| D-4 | The only change to DDEV's site config is inside `location ~ \.php$`: the `fastcgi_*` body becomes `proxy_pass http://rapira_backend$request_uri;` plus proxy headers | A named `location @app` reached from a rewritten `try_files` | `proxy_pass` forwards the **rewritten** URI, so `try_files … /index.php?$query_string` would hand the app `/index.php` and lose the real path. `$request_uri` is the unmodified original request line including its query, and a `proxy_pass` carrying a URI does not append `$args` — the `REQUEST_URI` semantics FastCGI gives today. Verified end to end through real nginx: `/cs/produkty?page=2` arrives as `REQUEST_URI=/cs/produkty?page=2`. Every other `try_files … /index.php` fallback — DDEV's own, and any in a user's `.ddev/nginx/*.conf` include — therefore keeps working unchanged |
| D-5 | A project config file is served as-is; its listen address must stay `127.0.0.1:8000` (or `0.0.0.0:8000`) | Pinning `--listen` on the command line (the v0.1.x design); rewriting the project's file | nginx hard-codes the upstream, but the add-on does not own the config file (D-7). Rapira's CLI is `rapira serve <CONFIG>` with no flags, so nothing can override the file. `127.0.0.1:8000` is Rapira's default listen address (verified: a toml with no `listen` binds there), so a config that omits `listen` just works; the README states the rule and a wrong port surfaces as a 502 |
| D-6 | No project config file → the daemon writes `/tmp/rapira-fallback.toml` (`listen = "127.0.0.1:8000"`, `[http.pool]` `mode = "classic"`, `entrypoint = "/var/www/html/${DDEV_DOCROOT}/index.php"`, `workers = 1`) and serves it | Failing with guidance; letting the pool size default | Rapira's classic mode re-runs the entrypoint per request and populates the CGI superglobals, so it serves a plain front controller for any framework with no app changes (verified: `REQUEST_URI`, `QUERY_STRING`, `$_GET`, `$_POST`, `$_COOKIE`, `php://input` and `HTTP_*` all correct — but read §5.3's `$_SERVER` table for what a proxy cannot supply). Without the fallback, `ddev add-on get` + `ddev restart` leaves a crash-looping daemon. Rapira's CLI accepts only a config path, so the fallback has to be a file; the entrypoint is absolute because relative paths resolve against the toml's own directory. `workers = 1` is pinned because Rapira's default is the **logical CPU count**, which a container inherits from the host — 16 on the development machine this was measured on. Out of the box that is 16 worker threads, each with its own PHP request state, for an add-on whose default mode re-runs the entrypoint per request anyway; a machine running several DDEV projects multiplies it. One worker also keeps the `redis` extension, which DDEV's image loads and Rapira calls unsafe with more than one worker, inside its safe range. The cap applies **only** to the fallback: a project that supplies a `rapira.toml` owns its own `[http.pool] workers` (D-7), and the add-on must not silently cap it |
| D-7 | The add-on never writes, copies or edits `rapira.toml`, and never touches app source | Copying a `#ddev-generated` `rapira.toml` into the project root; `composer require`-ing a framework bundle | A generated file in the project root is overwritten on re-install and deleted on removal, putting user edits at risk. DDEV bind-mounts the project, so the user's own file is live and entirely theirs. `example.rapira.toml` ships in the repo as a reference and is not installed |
| D-8 | The ZTS build reads `/etc/php/<v>/embed/php.ini` and `/etc/php/<v>/embed/conf.d` (its `--with-config-file-path` and `--with-config-file-scan-dir`), and both are **symlinked onto php-fpm's** | Writing individual overrides into the embed `conf.d` | Without the links the build reads no ini at all, so PHP's built-in defaults apply where DDEV configures fpm (`memory_limit` 128M vs 1024M, `upload_max_filesize` 2M vs 100M, `post_max_size` 8M vs 100M), and since every php-src and PECL module is built `shared` (D-3), no `extension=` line runs and `pdo_pgsql`, `intl`, `redis` and the rest stay unloaded. And `/start.sh:46-47` copies `.ddev/php/*.ini` into `cli/conf.d` and `fpm/conf.d` only, so **every user ini override would be invisible to Rapira**. Patching the keys one at a time is a symptom fix; the cause is that the build reads a different ini tree. Symlinking both onto fpm's fixes all of it at once, and makes the profiler toggles agree too: `enable_xdebug`, `enable_xhprof` and their `disable_*` pairs switch modules in fpm's `conf.d`, which Rapira reads. `conf.d` stays a symlink. `php.ini` starts as one, and `/start.sh:38` turns it into a copy at each container start: it runs `perl -pi` over `$(find /etc/php -name php.ini)` to set the timezone, and `perl -pi` replaces a symlink with a regular file (verified). The copy is identical to fpm's file, because the same substitution runs on both and the timezone is the only thing `/start.sh` writes. `conf.d` is what carries `.ddev/php/*.ini` and the profiler toggles. IT-002 and IT-003 assert the result |
| D-9 | `enable_xdebug`, `disable_xdebug`, `enable_xhprof`, `disable_xhprof` are patched to bounce the daemon | Documenting `ddev rapira-restart` as a manual follow-up | Those four scripts bounce `webextradaemons:*` only when `DDEV_WEBSERVER_TYPE = generic`, else they `killall -USR2 php-fpm` (read out of the v1.25.2 image). libphp reads its ini once at startup, so under D-1 a resident Rapira worker would never see the toggle. Replacing that one line in exactly those four files is the cause-level fix. The replacement is `supervisorctl stop` followed by `supervisorctl start` rather than `restart` (D-17), and is redirected to `/dev/null` because `/start.sh:85` calls `disable_xdebug` before supervisord exists, where an unredirected `supervisorctl` prints `unix:///var/run/supervisor.sock no such file` on every container start (verified). The `sed` matches `killall -USR2 php-fpm 2>/dev/null` in full so no stray redirect is left behind. The wildcard bounces *every* extra daemon, matching what DDEV's own `generic` branch does; `ddev rapira-restart` is the narrow form |
| D-10 | `nginx_full/nginx-site.conf` carries **no** DDEV generated-file marker, and a host-side `removal_action` deletes it | Redefining `location ~ \.php$` from a supported `.ddev/nginx/*.conf` include | That include is pulled in *inside* the same `server {}` block, so a second `location ~ \.php$` is a duplicate-location error, and it is included after DDEV's, so it could not win regex ordering either. A markerless `nginx_full/nginx-site.conf` is DDEV's own documented ownership mechanism (`README.nginx_full.txt` instructs exactly this). DDEV owns any such file in which its generated-file marker appears **as a substring anywhere, comments included**, and regenerates it back to php-fpm on every start; for the same reason it refuses to auto-remove a markerless one, so the `removal_action` (guarded by the `ddev-rapira-managed` sentinel) does it. Side effect worth knowing: `GenerateWebserverConfig` (`ddevapp.go:2360-2369`) iterates a Go map of six webserver config targets and `return nil`s on the first one lacking the signature, so once our file is installed the other five (`apache/apache-site.conf`, `seconddocroot.conf.example`, the `nginx_full` README…) may or may not be re-rendered on a given start, depending on map order. Harmless today; it means a future DDEV update to those files may not land |
| D-11 | Hard-fail install on any PHP other than 8.4 / 8.5 | Warning and continuing | Rapira publishes `php8.4` and `php8.5` builds only — every release asset since v0.6.0. Any other `DDEV_PHP_VERSION` has no binary to install, so the build would fail later and less clearly |
| D-12 | Hard-fail install on any project type other than `php` and `symfony` | Shipping one nginx file for every type | DDEV v1.25.2 ships a distinct `nginx-site-<type>.conf` for 23 project types. `nginx-site-symfony.conf` differs from `nginx-site-php.conf` in its two leading comment lines only (verified by diff), but `laravel`, `drupal*`, `magento*`, `typo3`, `shopware6`, `wordpress` and the rest carry real extra rules. Installing this add-on's copy on one of those would silently replace that project's routing. A gate fails loudly instead. The gate is one-shot: changing the project type *after* install keeps the php/symfony routing, because DDEV then declines to regenerate the markerless file. That is a §9 row rather than a post-start hook — a rare, self-inflicted and recoverable state does not earn a check on every `ddev start` |
| D-13 | One custom command, `ddev rapira-restart` | A `ddev rapira` CLI passthrough | Rapira's subcommands are `serve` and `pack` (`rapira --help` on v0.11.0: `serve`, `pack`, `help`) — there is no `reset`, `workers` or `stop` for a passthrough to reach, `pack` builds a standalone executable that a DDEV project has no use for, and `ddev rapira serve` would start a second server fighting for port 8000. Reloading resident workers after a code edit is the one operation that needs a command. `supervisorctl restart` also *starts* a stopped program, so the same command recovers the D-16 case |
| D-14 | The daemon's logic lives in a shell script installed into the image; `config.rapira.yaml`'s `command:` is a single bare word with **no quote characters** | Inlining `bash -c '…'` in the YAML | DDEV interpolates the value into `command=bash -c "%s; exit_code=$?; …"` (`config.go:1015`) and supervisord then `shlex.split`s the line, so every quote in the value is stripped: `[ -f "$config" ]` becomes `[ -f $config ]`, which mis-parses a path containing a space and falls through to classic mode with exit status 0 — a silent wrong-config failure. An odd number of quotes makes shlex raise and takes the whole web container down |
| D-15 | Before compiling, the build upgrades every installed `php<v>-*` package to sury's current patch (`apt-get install --only-upgrade`) | Compiling the patch the image shipped with | `rapira-build-php` compiles the version `php<v>` reports, so after the upgrade php-fpm, the CLI and Rapira run one patch, and fpm's PECL packages sit at the current sury versions the script's table pins (D-3). `--only-upgrade` installs no package the image lacked. The upgrade is undated: a rebuild next month gets a newer patch. §5.4 step 10 prints `php<v> -v` so the build log records it |
| D-17 | Everything that bounces the daemon runs `supervisorctl stop` then `supervisorctl start`, never `supervisorctl restart` | `restart` | `restart` respawns before Rapira has released the listening socket, so the new process dies with `bind 127.0.0.1:8000 / Address already in use (os error 98)`, supervisord drops to `BACKOFF`, and the site 502s for about a second. Measured on a live project with a warm keepalive connection: `ddev rapira-restart` built on `restart` failed 2 of 3 runs and left one 502; built on `stop` + `start` it succeeded 4 of 4 with the site answering 200 each time. The same substitution therefore goes into the D-9 scripts, where the failure would otherwise be silent behind their `/dev/null` |
| D-16 | A container restarted outside `ddev` leaves Rapira stopped, and the add-on does not try to prevent it | A `web-entrypoint.d` self-heal script | DDEV's supervisord stanza sets `autostart=false` (`config.go:1017`) and starts the daemons host-side afterwards, so `docker restart ddev-<p>-web` brings up nginx and php-fpm but not Rapira; `/healthcheck.sh` probes only `/phpstatus` and whether `php-fpm`, `nginx` or `apache2` run, so the container reports healthy while every PHP request 502s. Overriding DDEV's own start sequencing from an add-on would fight the platform for a case `ddev start` already handles; §9 documents the symptom and the one-command recovery |

**Irreversibility list:** the public repository name `FluffyDiscord/ddev-rapira` and the add-on name `rapira` (what `ddev add-on remove` takes) — both baked into every user's `.ddev/addon-metadata/`. Decided with the owner, 2026-09-06.

**Naming constraint (owner requirement, 2026-09-06):** no file in this repository may name the other PHP application server the owner maintains an add-on for, its config filename, its env-var prefix, or its vendor namespace. TC-007 holds the exact pattern and is the single place in the repository where those literals appear; it excludes only itself. The constraint covers `docs/`, `tests/` and `.github/` — `export-ignore` only affects `git archive`, so those paths stay visible on GitHub — and it binds commit messages, the repository description and its topics (TC-007 checks the last two through `gh repo view`).

## 4. Repository layout

```
ddev-rapira/
├── install.yaml                      manifest (not installed)
├── config.rapira.yaml                → .ddev/                   #ddev-generated
├── nginx_full/nginx-site.conf        → .ddev/nginx_full/        MARKERLESS (D-10)
├── web-build/Dockerfile.rapira       → .ddev/web-build/         #ddev-generated
├── web-build/rapira-daemon.sh        → .ddev/web-build/         #ddev-generated (build-context file, D-14)
├── web-build/rapira-build-php.sh     → .ddev/web-build/         #ddev-generated (build-context file, D-3)
├── commands/web/rapira-restart       → .ddev/commands/web/      #ddev-generated
├── example.rapira.toml               reference, not installed
├── README.md · LICENSE · .gitattributes · .gitignore
├── docs/design.md                    this file (export-ignored)
├── tests/{test.bats,testdata/*}      (export-ignored)
└── .github/workflows/tests.yml       (export-ignored)
```

Nothing is written outside `.ddev/`. Any non-`Dockerfile*` file in `.ddev/web-build/` is copied into the web image's build context (`config.go:1368`, `isNotDockerfileContextFile` at `:1722`), which is how `rapira-daemon.sh` and `rapira-build-php.sh` reach their `COPY`.

## 5. File specifications

**Execution context, once, for every action in `install.yaml`:** DDEV runs add-on bash actions **on the host** (`addons.go:177` → `processBashHostAction`), never in the web container — so every path is `${DDEV_APPROOT}/.ddev/…`. DDEV prepends `set -eu -o pipefail` (`addons.go:190`), so a bare `grep -q` that finds nothing aborts the action; every test must sit inside an `if`. Action bodies are Go templates (`addons.go:191`), so a literal `{{` would break parsing. Order is `pre_install_actions` → `project_files` copy → `post_install_actions` (`addons.go:1314`, `:1330`, `:1393`); `removal_actions` run before the project files are removed (`addons.go:961-971`). `DDEV_APPROOT`, `DDEV_DOCROOT`, `DDEV_PHP_VERSION` and `DDEV_PROJECT_TYPE` are exported to those actions (`ddevapp.go:2875,2895,2901,2903`).

### 5.1 `install.yaml`

`name: rapira`. `project_files`: the six `.ddev/` paths above. `ddev_version_constraint: '>= v1.24.10'` — origin: an arbitrary declared floor; only v1.25.2 (locally) and CI's `stable` + `HEAD` are tested, and older releases are untested rather than known-broken.

`pre_install_actions`:

1. **PHP gate** (D-11) — exit 2 unless `DDEV_PHP_VERSION` is `8.4` or `8.5`, naming `ddev config --php-version=8.5`.
2. **Project-type gate** (D-12) — exit 2 unless `DDEV_PROJECT_TYPE` is `php` or `symfony`, naming the type it found and why.
3. **nginx override guard** (D-10, AC-8) — on `${DDEV_APPROOT}/.ddev/nginx_full/nginx-site.conf`:
   - contains the `ddev-rapira-managed` sentinel → copy it to `${DDEV_APPROOT}/.ddev/nginx-site.conf.ddev-rapira-backup-<epoch>` — the `.ddev` root, **not** `nginx_full/`, because DDEV copies that whole directory into the container's `sites-enabled/` — print that path, then `rm -f` the original so the `project_files` copy installs the current version. Without the `rm` an upgrade is impossible: DDEV refuses to overwrite a file lacking its own marker (*"NOT overwriting %s. The #ddev-generated signature was not found in the file"*). The backup exists because the `rm` would otherwise silently discard hand edits.
   - exists, no sentinel, and no DDEV generated-file marker → exit 2: the user owns this file, and installing would either clobber their work or silently skip the one file that carries the whole proxy wiring, leaving php-fpm serving 200s.
   - otherwise (DDEV's own generated file, or absent) → leave it; the copy overwrites it.

`post_install_actions`:

4. `sed` the shipped override's `root /var/www/html/public;` to `root /var/www/html/${DDEV_DOCROOT};` — the add-on patches only a file it owns. An empty `DDEV_DOCROOT` (a project served from its root) yields `root /var/www/html/;`, which is the form Rapira's fallback entrypoint `/var/www/html//index.php` also resolves to.
5. Assert the installed override carries the sentinel **and** `proxy_pass http://rapira_backend`; exit 2 naming the file otherwise, so a skipped copy fails the install instead of leaving php-fpm serving.
6. Print, in this order: **`ddev restart` is required** (DDEV prints no such hint itself, and until it runs the project still serves through php-fpm); `git add -f .ddev/nginx_full/nginx-site.conf` — DDEV passes that path to `CreateGitIgnore` (`config.go:1635`), but `CreateGitIgnore` only emits an entry while the target still carries DDEV's marker (`utils.go:242-247`), so the path is ignored until the next `ddev start` regenerates `.gitignore` without it and plain `git add` starts working (verified both states). `-f` is correct in the window that matters and harmless afterwards; the trusted-proxy requirement (§5.3), whose header list omits `x-forwarded-port`; and, when the file the daemon would load is absent, that classic mode is the fallback (D-6). That last check must resolve `RAPIRA_CONFIG_FILE` from `.ddev/.env.web` first — DDEV injects only `.ddev/.env.<add-on name>` into the action's environment (`addons.go:274`), so a hard-coded `rapira.toml` check would claim there is no config file for a project that has one under another name.

`removal_actions`: delete `${DDEV_APPROOT}/.ddev/nginx_full/nginx-site.conf` when it carries the sentinel, and print `git rm --cached .ddev/nginx_full/nginx-site.conf` — a force-added file stays tracked, so without that the next branch switch restores an override pointing at a port nothing listens on.

### 5.2 `config.rapira.yaml`

```yaml
#ddev-generated
webserver_type: nginx-fpm
web_extra_daemons:
  - name: "rapira"
    command: "rapira-daemon"
    directory: /var/www/html
```

`command` is one bare word with no quote characters, for the reason in D-14. `directory: /var/www/html` is what makes a relative `rapira.toml` resolve.

`web-build/rapira-daemon.sh`, installed to `/usr/local/bin/rapira-daemon`:

```bash
#!/usr/bin/env bash
#ddev-generated
set -eu

config="${RAPIRA_CONFIG_FILE:-rapira.toml}"

if [ ! -f "$config" ]; then
    config=/tmp/rapira-fallback.toml
    cat > "$config" <<TOML
[http]
listen = "127.0.0.1:8000"

[http.pool]
mode = "classic"
entrypoint = "/var/www/html/${DDEV_DOCROOT:-}/index.php"
workers = 1
TOML
fi

exec rapira serve "$config"
```

`RAPIRA_CONFIG_FILE` is set with `ddev dotenv set .ddev/.env.web`, which DDEV injects into the web container's environment; supervisord's stanza declares no `environment=`, so the child inherits it (both it and `DDEV_DOCROOT` verified present in the web container's `/proc/1/environ`). `${DDEV_DOCROOT:-}` is guarded because `set -u` would otherwise abort on an unset value.

### 5.3 `nginx_full/nginx-site.conf`

Take DDEV v1.25.2's `pkg/ddevapp/webserver_config_assets/nginx-site-symfony.conf` verbatim and make exactly four edits, leaving every other line — including the position of `include /etc/nginx/monitoring.conf;` near the top of the `server` block — untouched:

1. Replace **template lines 1–7** (the two descriptive comment lines and the four-line `#ddev-generated` block) with the sentinel line, an ownership line, and the one warning a reader cannot derive from the file — that DDEV searches it for its own marker as a substring, so the token must never appear here, comments included (D-10):
   ```nginx
   # ddev-rapira-managed
   # Owned by the ddev-rapira add-on. Replaced on `ddev add-on get`, deleted on `ddev add-on remove`.
   # Never write DDEV's generated-file marker in this file: DDEV searches for it as a
   # substring and would take the file over, restoring php-fpm routing on the next start.
   ```
   Everything else a reader might want — what the proxy block does to `$_SERVER`, where additive rules belong — lives in the README, not here.
2. Insert the `map` and the `upstream` above `server {`.
3. Render `{{ .Docroot }}` as `/var/www/html/public` (post_install rewrites it, §5.1 step 4).
4. Replace the body of `location ~ \.php$` — everything after `try_files $uri =404;` — with the proxy block.

```nginx
map $http_x_forwarded_proto $rapira_forwarded_proto {
    ""      $scheme;
    default $http_x_forwarded_proto;
}

upstream rapira_backend {
    server 127.0.0.1:8000;
    keepalive 16;
}
```
```nginx
    location ~ \.php$ {
        try_files $uri =404;
        proxy_pass http://rapira_backend$request_uri;
        proxy_http_version 1.1;
        proxy_set_header Connection "";
        proxy_set_header Host $http_host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $rapira_forwarded_proto;
        proxy_set_header X-Forwarded-Host $host;
        proxy_read_timeout 10m;
    }
```

The `map` and `upstream` need http context; `nginx.conf:137` includes `sites-enabled/*.conf` inside `http {}`, so the top of this file qualifies (verified — `nginx -t` passes and the site serves). A variable in `proxy_pass` does not prevent using an upstream group: nginx searches the declared groups for the name first, so `keepalive` applies and no resolver is needed. DDEV's own `$fcgi_https` map at `nginx.conf:128` (`default off; https on;`) proves the router forwards `X-Forwarded-Proto` rather than TLS, but it yields `on`/`off` rather than a scheme, so it cannot be reused here. `proxy_read_timeout 10m` carries over DDEV's `fastcgi_read_timeout 10m`. `/xhprof`'s nested `location ~ \.php$` (inside `location ^~ /xhprof`) out-scopes this block, so the xhprof UI keeps its php-fpm socket.

**What the app loses with `fastcgi_params`, measured through real nginx + Rapira:**

| `$_SERVER` key | Under php-fpm | Under Rapira | Compensation |
|---|---|---|---|
| `SERVER_NAME` | the request's host | **`localhost`**, regardless of the `Host` header | Read `HTTP_HOST`, or a trusted `X-Forwarded-Host` |
| `SERVER_PORT` | 80 (nginx's own port, even for an HTTPS request through the router) | **8000** (Rapira's listen port) | None, deliberately. `X-Forwarded-Port` is **not** sent: nginx's `$server_port` is its own listening port, so it would say `80` for a request the router terminated as HTTPS, and a framework that trusts it generates `https://host:80/` URLs — verified on a real Sylius page before the header was removed. With the header absent, Symfony derives 443 from the forwarded scheme |
| `HTTPS` | `on` / `off` | **empty** — Rapira terminates no TLS | Trusted `X-Forwarded-Proto` |
| `REMOTE_ADDR` | the client | **`127.0.0.1`** — nginx is the peer | Trusted `X-Real-IP` / `X-Forwarded-For` |
| `REQUEST_SCHEME` | `https` | `http` | Trusted `X-Forwarded-Proto` |
| `SERVER_ADDR`, `DOCUMENT_URI`, `REMOTE_USER`, `REDIRECT_STATUS` | set by `fastcgi_params` | **absent** | None — a proxy cannot supply them |
| `SERVER_SOFTWARE` | `nginx/<version>` | `Rapira` | None |
| `CONTENT_TYPE` | `''` when absent | **absent** when absent | `isset()` differs; use `?? ''` |
| `fastcgi_split_path_info` | splits `PATH_INFO` | — | Rapira runs one entrypoint per request; nothing to split |
| `fastcgi_pass_header "X-Accel-*"` | forwarded to the client | nginx **acts** on `X-Accel-Redirect` / `X-Accel-Buffering` instead | Kept deliberately: honouring `X-Accel-Buffering: no` is what a resident-worker app relies on in production. DDEV set the pass-through for its own test suite |

**Trusted proxies (required, app-side).** Everything in the "Compensation" column needs the app to trust the proxy, e.g. Symfony `framework.trusted_proxies: '127.0.0.1'` with `trusted_headers: ['x-forwarded-for','x-forwarded-proto','x-forwarded-host']`. Without it `Request::isSecure()` is false, generated URLs are `http://…:8000`, and every client IP is `127.0.0.1`. `x-forwarded-port` is absent from that list on purpose (see the `SERVER_PORT` row). README §Trusted proxies states this; the add-on cannot set it (D-7).

### 5.4 `web-build/Dockerfile.rapira`

`#ddev-generated`, `ARG RAPIRA_VERSION=v0.11.0`. `DDEV_PHP_VERSION` is already in scope from DDEV's generated header (`config.go:1204ff`) — do **not** re-declare it, or it shadows to empty. Two `COPY`s and one `RUN` opening with `set -eux -o pipefail` (that header also sets `SHELL ["/bin/bash","-c"]`, so `pipefail` is available; it makes the `nightly` lookup, the `dpkg-query | awk` package list and the final `php -v | head` fail on their first command):

1. `COPY rapira-daemon.sh /usr/local/bin/rapira-daemon`, `COPY rapira-build-php.sh /usr/local/bin/rapira-build-php`, and `chmod +x` both.
2. Map `dpkg --print-architecture` to Rapira's asset name (`amd64`→`x86_64`, `arm64`→`aarch64`); anything else exits 1 naming the limitation.
3. Resolve the asset prefix: `rapira-${RAPIRA_VERSION}` for a release tag; for `nightly`, whose asset names carry the build's commit hash and change on every run (`rapira-v<x>-nightly.<sha>-…`), the one `rapira-*-SHA256SUMS.txt` name listed by `https://api.github.com/repos/rapira-rs/rapira/releases/tags/nightly`, minus that suffix. Download `<prefix>-php<v>-linux-<arch>.tar.gz` and `<prefix>-SHA256SUMS.txt`, `sha256sum --ignore-missing -c` the tarball, then `tar -xz -C /usr/local/bin --strip-components=2 "${release}/bin/rapira"` — the binary only, not the tarball's `libphp.so`, which step 7 replaces. The checksum earns its place because §6 invites users to bump `RAPIRA_VERSION`.
4. `apt-get update -qq` — **required**: `/var/lib/apt/lists/` is empty in the DDEV web image (verified), so the upgrade below finds nothing to upgrade to without it.
5. List every installed `php<v>-*` package (`dpkg-query` status `ii`) and `apt-get install -y --no-install-recommends --only-upgrade -o Dpkg::Options::=--force-confold -o Dpkg::Options::=--force-confdef` them (D-15). The `Dpkg` options are **required, not cosmetic**: upgrading `php<v>-fpm` prompts for DDEV's modified `php-fpm.conf` conffile, which fails the build non-interactively (verified). `--force-confold` keeps DDEV's file.
6. `rapira-build-php "${DDEV_PHP_VERSION}"` (D-3), a `set -eux -o pipefail` script that:
   1. records the installed packages, then installs the build toolchain and the `-dev` packages the extensions compile against;
   2. downloads the php.net source of the exact `PHP_VERSION` that `php<v>` reports and checks it against the sha256 from `https://www.php.net/releases/index.php?json&version=<version>`;
   3. configures it with `--enable-zts --enable-embed=shared --disable-zend-signals`, `--with-config-file-path=/etc/php/<v>/embed` and `--with-config-file-scan-dir=/etc/php/<v>/embed/conf.d`, every php-src module DDEV ships separately as `shared`, and builds into `--prefix=/opt/rapira-php`;
   4. builds each PECL extension of its pinned table (version, sha256, configure flags) with the new `phpize`, `igbinary` and `msgpack` first because `memcached` and `redis` compile against their headers;
   5. purges only the build packages it added, then fails if `ldd` reports a library of `libphp.so` or of an extension as `not found`;
   6. fails naming every module that fpm's `conf.d`, `mods-available/xdebug.ini` or `mods-available/xhprof.ini` loads and the build's `extension_dir` lacks.
7. `mkdir -p /usr/local/lib/rapira "/etc/php/<v>/embed"`, then `ln -sf /opt/rapira-php/lib/libphp.so /usr/local/lib/rapira/libphp.so`. The `mkdir` is required: step 3 extracted only the binary, no package creates the `embed` directory, and `ln` does not create parents. The tarball binary's RUNPATH is `$ORIGIN/../lib/rapira` (`readelf -d`, verified), so from `/usr/local/bin` it resolves exactly there.
8. Point the build's ini paths at php-fpm's (D-8): `rm -f` the embed `php.ini` and `ln -s` fpm's onto it; `rm -rf` the embed `conf.d` and `ln -s` fpm's onto it. `conf.d` stays a symlink. `php.ini` stays one only until the container starts: `/start.sh:38` runs `perl -pi` over `$(find /etc/php -name php.ini)` to set the timezone, which turns it into a regular file identical to fpm's at each start (D-8).
9. `sed -i` replacing the whole `killall -USR2 php-fpm 2>/dev/null` with `supervisorctl stop 'webextradaemons:*' >/dev/null 2>&1; supervisorctl start 'webextradaemons:*' >/dev/null 2>&1` over exactly `/usr/local/bin/enable_xdebug`, `/usr/local/bin/disable_xdebug`, `/usr/local/bin/enable_xhprof`, `/usr/local/bin/disable_xhprof` (D-9, D-17). The `&` in `2>&1` must be escaped in the replacement, or `sed` splices the matched text in. Never a glob: `/usr/local/bin/*xdebug*` also matches the 6,379,424-byte `xdebugctl` binary, which `sed -i` would corrupt silently.
10. Build-time checks, after every step above: `/opt/rapira-php/bin/php -d display_startup_errors=1 -m` must print nothing to stderr, so every module the shared `conf.d` loads starts without a warning; `/opt/rapira-php/bin/php -r 'exit(PHP_ZTS ? 0 : 1);'` proves the build is thread-safe; `rapira --version` links `libphp.so` through its RUNPATH, so it proves step 7's symlink resolves, not merely that step 3 downloaded something; `php<v> -v | head -n 1` puts D-15's PHP patch level in the build log.

### 5.5 `commands/web/rapira-restart`

`#ddev-generated`, DDEV's `## Description:` / `## Usage:` headers, then `supervisorctl stop webextradaemons:rapira` followed by `exec supervisorctl start webextradaemons:rapira` (D-17). `start` on a stopped program is what also makes this the recovery for D-16.

### 5.6 `example.rapira.toml`

Not installed. Carries `[http.pool] mode = "classic"`, `entrypoint = "public/index.php"`, and a comment that `[http] listen` must stay on port 8000 (D-5).

### 5.7 `README.md`

Written fresh, never adapted from another add-on's README (§3 naming constraint). Badges, an AI-authorship note, a resources list and a credits line may surround it; the substance is this section list, in this order:

1. **Install** — `ddev add-on get FluffyDiscord/ddev-rapira`, then `ddev restart`, then `git add -f .ddev/nginx_full/nginx-site.conf`.
2. **Requirements** — DDEV `>= v1.24.10`; Rapira `v0.11.0`+; PHP 8.4 or 8.5; project type `php` or `symfony`; amd64 or arm64.
3. **One paragraph on libphp** — Rapira embeds a thread-safe one, so the add-on compiles a thread-safe build of the image's own PHP and points it at php-fpm's configuration; the project keeps its PHP version, extensions and ini, and DDEV's own features keep working. Link to Rapira's installation docs. A second short paragraph says the first start after installing compiles PHP for several minutes. No architecture diagram and no inventory of what the add-on changes internally: a reader installing a DDEV add-on expects DDEV to keep working, and the mechanism is this document's job (owner, 2026-09-06).
4. **Trusted proxies** — the §5.3 snippet verbatim, plus the §5.3 `$_SERVER` table itself, so a reader sees `REQUEST_SCHEME`, the absent `SERVER_ADDR` / `DOCUMENT_URI` / `REMOTE_USER` / `REDIRECT_STATUS` and the `CONTENT_TYPE` `?? ''` note, not only the two headline cases.
5. **Configuration** — the §6 knob table; `rapira.toml` is the project's own file and classic mode is the fallback when it is absent.
6. **`ddev rapira-restart`** — when a code edit needs it, and that it also recovers a stopped daemon (D-16).
7. **Removal** — `ddev add-on remove rapira`, then `git rm --cached .ddev/nginx_full/nginx-site.conf`.
8. **Known limitations** — D-12's project-type gate, D-16, Rapira `v0.9.2` and older (stay on add-on `v0.2.1`; `v0.8.1` and older have a different CLI and need add-on `v0.1.1`), the config format (`[http.pool]`, `workers`, `[server]`), an extra `php<v>-*` extension package failing the build (D-3), `redis` with more than one worker (D-6), and `ddev blackfire` not reaching Rapira.

No comparison to, or mention of, any other PHP application server.

## 6. Configuration knobs

| Knob | Default | How to change |
|---|---|---|
| Docroot (the override's nginx `root`) | `${DDEV_DOCROOT}`, set at install | Edit `root` in `.ddev/nginx_full/nginx-site.conf`, `ddev restart`. Any edit to that file is replaced on the next `ddev add-on get` (a timestamped backup is left beside it); put additive rules in `.ddev/nginx/*.conf`, which the override still `include`s at its last line |
| Which Rapira config file the daemon loads | `rapira.toml`, else classic mode on the docroot's `index.php` | `ddev dotenv set .ddev/.env.web --rapira-config-file=rapira.dev.toml && ddev restart` |
| Rapira version | `v0.11.0` | `ARG RAPIRA_VERSION` in `.ddev/web-build/Dockerfile.rapira` (a release tag from `v0.11.0` on, or `nightly`), `ddev restart`. A newer nightly needs `ddev utility rebuild`: the `RUN` line does not change, so Docker's layer cache keeps the old build. Both a changed tag and a rebuild re-run the whole `RUN`, so PHP compiles again for several minutes |
| Workers | `1`, on the no-config fallback only (D-6) | Write a `rapira.toml` and set `[http.pool] workers` — a project config is served as-is |

## Assumptions

| Assumption | If wrong, then… |
|---|---|
| php.net publishes the source of every patch sury ships, with its sha256 in `releases/index.php?json&version=<version>` | The source download or its checksum fails the image build in `rapira-build-php`; rebuild once php.net lists the release |
| Each pinned PECL version in `rapira-build-php` compiles against the current PHP patch with ZTS | That extension's `make` fails the image build; bump its row in the table (version, sha256) |
| The libraries the compiled PHP and extensions link stay installed after the build packages are purged, because sury's own `php<v>-*` packages depend on the same ones | The `ldd` check fails the image build and prints the missing library |
| DDEV's web image enables no module outside the set `rapira-build-php` compiles | The module check fails the image build naming the module; add it to the configure flags or the PECL table |
| Rapira runs its pool as threads named `rapira-http-<n>` inside one `rapira` process (verified on `v0.11.0`) | IT-001 and IT-006 count zero workers and fail; update the thread name they count |
| A Rapira release keeps publishing `linux-x86_64` / `linux-aarch64` tarballs named `<prefix>-php<v>-linux-<arch>.tar.gz` plus `<prefix>-SHA256SUMS.txt`, where `<prefix>` is `rapira-<tag>` for a release tag (present for v0.6.0, v0.7.0 and v0.8.1 — checked) and exactly one `rapira-v<x>-nightly.<sha>` on the `nightly` tag | The `curl -f` or the checksum fails the image build loudly; correct the asset name. A build that runs while the nightly assets are being replaced can see two SUMS names or none and fails the same way; rebuild |
| The GitHub API answers the unauthenticated nightly lookup (60 requests/hour per IP) | A `nightly` build fails at the lookup; retry later or pin a release tag |
| **arm64 works.** The release download, checksum, RUNPATH symlink, `rapira --version` and the daemon were verified on arm64 in `ddev/ddev-webserver:v1.25.4` with a Rapira `v0.8.1` nightly; the ZTS compile and the full bats suite have not run there | The compile or a module check fails the arm64 image build, or a runtime-only arm64 defect surfaces at the first request |
| **PHP 8.4 works.** The ZTS compile, the PECL pins and the module check ran only against DDEV's PHP 8.5 image; every bats project uses `--php-version=8.5` | A PECL pin or a configure flag fails the 8.4 image build; the build log names the step |
| `127.0.0.1:8000` stays Rapira's default listen address (verified on a `v0.8.1` nightly) | A project config without `listen` binds elsewhere → 502; set `listen` explicitly |
| `[http.pool] mode` defaults to `dispatcher`, so a config file that omits `mode` will not serve a plain front controller | IT-006 fails; the shipped `example.rapira.toml` sets `mode` explicitly, and the README says to |
| DDEV keeps including `sites-enabled/*.conf` inside `http {}` | nginx refuses to start on the `map` / `upstream`; move them to a separate `nginx_full/*.conf` file |
| DDEV keeps gating the xdebug/xhprof daemon restart on `webserver_type = generic` | The `sed` becomes a silent no-op; IT-003 catches it by asserting the old string is absent from all four scripts |
| `web_extra_daemons` from `config.rapira.yaml` merges with, rather than replaces, a list already in `config.yaml` | A project with its own extra daemon loses it on install; IT-008 asserts both daemons run |

## Open Questions

| Question | Why it matters | Blocks |
|---|---|---|
| OQ-1 — Widen D-12 beyond `php` / `symfony` by shipping per-type nginx overrides, or by patching the project's generated file in place? | `laravel`, `drupal*`, `wordpress` are large DDEV audiences that the gate currently turns away | Nothing; the gate fails loudly today |
| OQ-2 — Add an arm64 dimension to CI (`runs-on: ubuntu-24.04-arm`), or leave arm64 declared-untested? | The Assumptions row is the only thing standing between arm64 users and a failed build | Nothing |

## 7. Anti-Patterns (DO NOT)

| Don't | Do instead | Why |
|---|---|---|
| Put a quote character in a `web_extra_daemons` `command:` | Invoke one bare word; put the logic in a script (D-14) | DDEV wraps the value in double quotes and supervisord `shlex.split`s the result, stripping every quote you wrote — silently, unless the count is odd, which takes the container down |
| Patch individual ini keys into the embed `conf.d` | Symlink the embed `php.ini` and `conf.d` onto php-fpm's (D-8) | The cause is that the ZTS build reads its own ini tree, not DDEV's. Key-by-key patching leaves `memory_limit`, the `extension=` lines, the user's `.ddev/php/*.ini` and the profiler toggles all wrong |
| Build a php-src extension in when DDEV's image ships it as its own module | Build it `shared` under the same name (D-3) | fpm's `conf.d` carries an `extension=` line for it, which a built-in copy turns into a "Module already loaded" warning on every start |
| Load sury's extension `.so` files into the ZTS build | Compile each extension against the ZTS build (D-3) | sury builds them non-thread-safe, and PHP refuses to load a non-thread-safe module into a ZTS build |
| Write DDEV's generated-file marker token into `nginx_full/nginx-site.conf`, comments included | Keep it markerless, sentinel `ddev-rapira-managed` | DDEV matches that token as a substring anywhere in the file and regenerates the file back to php-fpm on the next start |
| Let `project_files` overwrite a previous markerless override | Back it up and `rm` it in `pre_install_actions` (§5.1 step 3) | DDEV refuses to overwrite a file lacking its marker, so every later version of the add-on would ship an nginx file that never lands |
| Use container paths (`/var/www/html/.ddev/…`) in any install or removal action | `${DDEV_APPROOT}/.ddev/…` | **All** add-on bash actions run on the host (`addons.go:177`), not only removal ones |
| Write a bare `grep -q` in an action | Wrap it in `if` | DDEV prepends `set -eu -o pipefail`, so a non-match aborts the whole action |
| Route PHP through a named `location` reached by a rewritten `try_files` | `proxy_pass http://rapira_backend$request_uri;` in `location ~ \.php$` | `proxy_pass` forwards the rewritten URI; the app would see `/index.php` and lose the real path (D-4) |
| `sed` the xdebug/xhprof scripts through a glob, or leave the replacement's output unredirected | Name all four paths; append `>/dev/null 2>&1` | `/usr/local/bin/*xdebug*` matches the `xdebugctl` binary, which `sed -i` corrupts silently; and `/start.sh` calls `disable_xdebug` before supervisord exists, so an unredirected `supervisorctl` prints an error on every container start |
| Assert the D-9 substitution by grepping for `webextradaemons` | Assert `killall -USR2 php-fpm` is **absent** from all four scripts | Each script already contains `supervisorctl restart 'webextradaemons:*'` in its `generic` branch, so a presence check passes before the patch too |
| Assert a profiler is loaded without asserting it was absent first | Check absence before the toggle and presence after (IT-003) | A profiler that Rapira loads unconditionally (an ini tree apart from fpm's, D-8) passes a presence-only check for the wrong reason |
| Disable php-fpm because Rapira serves the app | Let it idle | `/phpstatus` (DDEV's container healthcheck) and the `/xhprof` UI `fastcgi_pass` to its socket |
| Rewrite or patch the project's `rapira.toml` to force the listen address | Serve it as-is and document the port rule (D-5) | The add-on does not own that file (D-7), and Rapira's CLI has no flag to override it |
| Bounce the daemon with `supervisorctl restart` | `supervisorctl stop` then `supervisorctl start` (D-17) | `restart` respawns before the listening socket is released, so the new process dies on `Address already in use` and the site 502s until `autorestart` catches up |
| Assume `.ddev/nginx_full/nginx-site.conf` gets committed by a plain `git add` | Tell the user `git add -f` | DDEV lists that path in the `.ddev/.gitignore` it generates while the file still carries DDEV's own marker, which is exactly the state right after install and before the next `ddev start` |
| Write the pre-install backup into `nginx_full/` | Write it to the `.ddev` root | DDEV copies everything under `nginx_full/` into the container's `sites-enabled/` |
| Interpolate a build arg into `COPY --from=` | Download in a `RUN` (D-2) | BuildKit refuses: *"variable expansion is not supported for --from"* |
| Re-declare `ARG DDEV_PHP_VERSION` in the Dockerfile fragment | Use the one DDEV's header already declares | A re-declaration with no default shadows it to empty |
| Upgrade the `php<v>-*` packages without `apt-get update` and `--force-confold` | Do both (§5.4 steps 4–5) | The image ships empty apt lists, and the `php<v>-fpm` upgrade prompts on DDEV's modified `php-fpm.conf` |
| Ship a `ddev rapira` passthrough | Only `ddev rapira-restart` (D-13) | `serve` is the only subcommand a running project could use; a passthrough can only start a second server on the same port |

## 8. Test Case Specifications

Bats, tagged so CI can shard them. `${DIR}` is the add-on repo; `ddev add-on get "${DIR}"` installs it.

### Static (`static` tag)

| ID | Check |
|---|---|
| TC-001 | `install.yaml`, `config.rapira.yaml` and `example.rapira.toml` parse (YAML / TOML) |
| TC-002 | Every installed file (`rapira-build-php.sh` included) carries DDEV's generated-file marker **except** `nginx_full/nginx-site.conf`, which must not contain the token anywhere |
| TC-003 | `nginx_full/nginx-site.conf` contains the `ddev-rapira-managed` sentinel, the `upstream rapira_backend` block and `proxy_pass http://rapira_backend$request_uri;`, and no `fastcgi_pass` |
| TC-004 | `config.rapira.yaml`'s `command:` is exactly `rapira-daemon` — asserted on the parsed YAML value, not by grepping the file, so a value carrying a quote fails rather than slipping through a shell pipeline (D-14) |
| TC-005 | `Dockerfile.rapira` copies `rapira-build-php.sh` into the image, names all four xdebug/xhprof script paths literally, symlinks the embed `php.ini` and `conf.d` onto fpm's and `libphp.so` onto `/opt/rapira-php`'s, verifies the tarball checksum, and checks `PHP_ZTS`; `rapira-build-php.sh` configures `--enable-zts` with its ini paths under `embed/`; the Dockerfile's `RUN` and the script both open with `set -eux -o pipefail` |
| TC-006 | `shellcheck` passes on `commands/web/rapira-restart`, `web-build/rapira-daemon.sh` and `web-build/rapira-build-php.sh` |
| TC-007 | No file names the products the §3 naming constraint forbids, and neither does the GitHub repository description or its topics (`gh repo view --json description,repositoryTopics`, skipped when `gh` is unauthenticated). This test holds the literal pattern and greps the whole repository for it, excluding `.git` and its own file — so the repository's only occurrence of those words is the assertion itself. The `gh` output is piped straight into `grep`, never re-expanded through a shell string: the description contains an apostrophe, and interpolating it into a quoted `bash -c` breaks the quoting |

### Integration (bats)

| ID | Tag | Flow | Verification |
|---|---|---|---|
| IT-001 | `serve` | `ddev config --project-type=php --php-version=8.5 --docroot=public`; `public/index.php` echoes `sapi=<php_sapi_name()>` and `uri=<$_SERVER['REQUEST_URI']>`; `public/asset.txt` = `static-ok`; `ddev add-on get "${DIR}"`; `ddev restart` | `curl https://…/some/path?q=1` → body contains `sapi=rapira` (AC-1) and `uri=/some/path?q=1` (AC-6); `curl https://…/asset.txt` → `static-ok` (AC-9); `ddev exec supervisorctl status` → `webextradaemons:rapira RUNNING`; `ddev exec grep 'proxy_pass http://rapira_backend' /etc/nginx/sites-enabled/nginx-site.conf`; exactly one `rapira-http-*` thread in `/proc/$(pgrep -x rapira)/task/*/comm` (AC-10). No `rapira.toml` exists, so this also proves D-6 (AC-2) |
| IT-002 | `runtime` | as IT-001, entrypoint printing `PHP_ZTS`, all six AC-3 ini values, `extension_loaded()` for `pdo_pgsql, pgsql, intl, bcmath, gd, zip, redis, igbinary, sodium, Zend OPcache, xdebug, xhprof`, `$_ENV['IS_DDEV_PROJECT']`, and `$_SERVER['HTTP_X_FORWARDED_PROTO']` | `PHP_ZTS` is true (AC-3); each of the six ini values equals what `parse_ini_file()` reads out of `/etc/php/<v>/fpm/php.ini` at test time — **not** what `ddev php -r 'echo ini_get(…)'` reports, which is the *CLI* ini and legitimately differs (`memory_limit` is `-1` there, `1024M` in fpm's, measured). Reading the reference at test time rather than hard-coding it means the test fails on a divergence between the SAPIs, not on a DDEV default change (AC-3); the ten always-on extensions `yes` and **`xdebug` / `xhprof` `no`** (AC-5's precondition); `IS_DDEV_PROJECT=true` (AC-4); forwarded proto is `https` for an `https://` request |
| IT-003 | `profilers` | as IT-001, then `ddev xdebug on` + request, then `ddev xhprof on` + request | the four scripts concatenated contain `killall -USR2 php-fpm` **zero** times and `supervisorctl start 'webextradaemons:*'` **four** times — a count, never `grep -L`'s exit status, which is 1 even when it lists files (measured on the DDEV image's grep) and would fail the job; `xdebug` absent before and loaded after the first toggle; `xhprof` absent before and loaded after the second, with `xdebug` back off (AC-5); `https://…/xhprof/` → 200, with the trailing slash — `/xhprof` is a 301 to it (AC-9) |
| IT-004 | `removal` | install; write a project `rapira.toml`; `ddev add-on remove rapira`; assert; **then** `ddev restart`; assert | before the restart: `.ddev/config.rapira.yaml` and `.ddev/nginx_full/nginx-site.conf` gone, `rapira.toml` untouched. After: `ddev exec grep php-fpm.sock /etc/nginx/sites-enabled/nginx-site.conf` succeeds (AC-7) |
| IT-005 | `gates` | (a) `--php-version=8.3` then `ddev add-on get`; (b) `--project-type=drupal11` then `ddev add-on get`; (c) a hand-written markerless `nginx_full/nginx-site.conf` with no sentinel, then `ddev add-on get` | each fails; output names 8.4/8.5, the project type, and the conflicting file respectively (D-11, D-12, §5.1 step 3) |
| IT-006 | `config` | `--docroot=web`; `ddev dotenv set .ddev/.env.web --rapira-config-file=rapira.dev.toml`; a `rapira.dev.toml` with `listen = "0.0.0.0:8000"`, `[http.pool]` `mode = "classic"`, `entrypoint = "web/index.php"`, `workers = 2`; install; restart | the override's `root` is `/var/www/html/web`; the site answers `sapi=rapira`; two `rapira-http-*` threads run in the `rapira` process, proving the named file was loaded rather than the one-worker fallback (D-5, D-6) |
| IT-007 | `reinstall` | install; append a marker comment to the installed override; `ddev add-on get "${DIR}"` a second time; `ddev restart` | the override no longer carries the marker comment but a `nginx-site.conf.ddev-rapira-backup-*` file does; the site still answers `sapi=rapira` (AC-8) |
| IT-008 | `daemons` | a project whose `config.yaml` already declares a `web_extra_daemons` entry; install; restart | `supervisorctl status` lists both that daemon and `rapira` as RUNNING (Assumptions, last row) |

CI matrix: `[stable, HEAD] × [static, serve, runtime, profilers, removal, gates, config, reinstall, daemons]` via `ddev/github-action-add-on-test@v2`.

## 9. Error Handling Matrix

| Error | Detection | Response | Recovery |
|---|---|---|---|
| PHP version other than 8.4 / 8.5 | `pre_install_actions` | `exit 2`, message names both | `ddev config --php-version=8.5` |
| Project type other than `php` / `symfony` | `pre_install_actions` | `exit 2`, names the type | change the type, or track OQ-1 |
| Project type changed **after** install | nothing — DDEV declines to regenerate the markerless override, so the php/symfony routing silently persists (D-12) | — | `ddev add-on remove rapira` |
| A user-owned `nginx_full/nginx-site.conf` | `pre_install_actions` | `exit 2`, names the file | back it up and remove it, then re-install |
| The override was not installed (copy skipped) | `post_install_actions` assertion | `exit 2` | as above |
| Architecture other than amd64 / arm64 | `case` in the Dockerfile | build fails with the reason | none — Rapira publishes no such build |
| Release asset renamed, removed, or corrupted | `curl -fsSL` under `pipefail`; `sha256sum -c` | build fails at the download or the checksum | correct `ARG RAPIRA_VERSION` |
| Binary or libphp symlink broken | `rapira --version` (§5.4 step 10) | build fails | pin an older `RAPIRA_VERSION` from `v0.11.0` on |
| `php<v>-fpm` conffile prompt during the package upgrade | dpkg | build fails without `--force-confold` | the Dockerfile passes it (§5.4 step 5) |
| PHP source or a PECL tarball missing, or its checksum wrong | `curl -fsSL` under `pipefail`; `sha256sum -c` in `rapira-build-php` | build fails at the download or the checksum | rebuild once php.net lists the patch; correct the PECL row |
| fpm loads a module the ZTS build lacks (a project's extra `php<v>-*` package) | `rapira-build-php`'s module check | build fails: *ddev-rapira can't build these modules for thread-safe PHP: …* | remove the package, or add the extension to `rapira-build-php` |
| A library the ZTS build links left with the purged build packages | `rapira-build-php`'s `ldd` check | build fails and prints the `not found` line | keep that package out of the purge |
| A module of the ZTS build warns at startup, or the build is not thread-safe | `php -m` stderr check and `PHP_ZTS` check (§5.4 step 10) | build fails | fix the module's configure flags in `rapira-build-php` |
| Daemon crash-loop (bad `rapira.toml`) | `ddev logs`, `supervisorctl status` | nginx returns 502 | fix the toml, `ddev rapira-restart` |
| Container restarted outside `ddev` | every PHP request 502s while the container reports **healthy** (D-16) | — | `ddev start`, or `ddev rapira-restart` (which starts a stopped program) |
| 200s served by php-fpm instead of Rapira | `php_sapi_name()` is `fpm-fcgi` | — | `ddev restart` was not run, or the override is missing / carries DDEV's marker; re-run `ddev add-on get` and `git add -f` it |
| Override restored by git after removal | 502s with the add-on uninstalled | — | `git rm --cached .ddev/nginx_full/nginx-site.conf` (printed by `removal_actions`) |
| Code edit not reflected | stale response in dispatcher/worker mode | — | `ddev rapira-restart`, or `mode = "classic"` for the edit loop |
| App generates `http://…:8000` URLs, or sees `127.0.0.1` as the client | wrong scheme/port in links, wrong IP in logs | — | configure trusted proxies (§5.3) |

## 10. References

| Topic | Location |
|---|---|
| Rapira source, config keys, releases | https://github.com/rapira-rs/rapira |
| Rapira documentation (classic / worker / dispatcher modes) | https://rapira.rs/docs/intro/ |
| Missing extensions in the shipped libphp | https://github.com/rapira-rs/rapira/issues/103 |
| Symfony integration (dispatcher mode) | https://github.com/FluffyDiscord/rapira-symfony-bundle |
| DDEV add-on authoring, `#ddev-generated`, `removal_actions` | https://docs.ddev.com/en/stable/users/extend/creating-add-ons/ |
| DDEV `webserver_type`, `web_extra_daemons`, custom nginx | https://docs.ddev.com/en/stable/users/extend/customization-extendibility/ |
| DDEV custom commands | https://docs.ddev.com/en/stable/users/extend/custom-commands/ |
| nginx `proxy_pass` with variables, `upstream`, `keepalive` | https://nginx.org/en/docs/http/ngx_http_proxy_module.html#proxy_pass |
| sury PHP packages (Debian trixie) | https://packages.sury.org/php |
| PHP source releases and their checksums | https://www.php.net/releases/ |
| PECL extension releases | https://pecl.php.net/ |
