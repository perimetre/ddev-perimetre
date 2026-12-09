[![tests](https://github.com/perimetre/ddev-perimetre/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/perimetre/ddev-perimetre/actions/workflows/tests.yml?query=branch%3Amain)

# ddev-perimetre

Périmètre's DDEV add-on for WordPress sites. It holds the DDEV tooling that's the same on every site; each site keeps only its own settings.

Today it provides `ddev pull`: a scrubbed copy of a site's production or staging database, plus the plugins and themes the repo doesn't track, and a local guard so the copy can't act on the outside world.

## Install on a site

```bash
ddev add-on get perimetre/ddev-perimetre
ddev restart
```

Then add the site's settings in `.ddev/perimetre.yaml` (below) and commit `.ddev/`. Update later with `ddev add-on update` and commit the result. New sites get all of this from the `wp-project-setup` skill.

## Site settings: `.ddev/perimetre.yaml`

Committed, the same for every developer. Nothing about a developer goes here.

| Key | What it is |
|---|---|
| `project` | Short project slug, used in SSH usernames |
| `environments.<prod\|staging>.host` | The Cloudways server's address |
| `environments.<prod\|staging>.path` | WordPress's folder on the server, as the app user sees it |
| `media_url` | Where missing uploads are served from, usually the production site URL. Leave it out for no fallback |
| `scrub.delete_options` | Options holding secrets (API keys, tokens), deleted after import |
| `scrub.empty_tables` | Tables with personal data (plugin tables, with prefix), emptied after import |
| `allowed_hosts` | Hosts WordPress may still call locally, on top of `*.wordpress.org` |

```yaml
project: flexdeco
media_url: https://www.flexdeco.com
environments:
  prod:
    host: 203.0.113.10
    path: /home/123456.cloudwaysapps.com/abcdefghij/public_html
  staging:
    host: 203.0.113.10
    path: /home/123456.cloudwaysapps.com/klmnopqrst/public_html
scrub:
  delete_options: []
  empty_tables: []
allowed_hosts: []
```

An optional `.ddev/perimetre-post-pull.sh`, also the site's own, runs in the web container after every import, for anything only that site needs.

## Pulling

```bash
ddev pull prod      # or: ddev pull staging
```

Each developer needs a Cloudways app user named `<user part of their git email>-<project>-<env>` (for example `yproulx-flexdeco-prod`), with their SSH key on it. The pull builds that name from `git config user.email`; set `PERIMETRE_SSH_USER` in your shell to override it. The SSH steps run on your machine with your own SSH setup.

What a pull does:

1. Checks the login and that WordPress answers at the configured path.
2. Exports the database over SSH and imports it locally.
3. Replaces the URL of the host WordPress runs on with the local one. On a headless site the home URL is the frontend's and is left as it is.
4. Scrubs it, every time:
   - users anonymized (`user<ID>`, `user<ID>@example.test`), every password set to `password`, sessions and application passwords removed
   - comment authors anonymized, admin email replaced
   - Gravity Forms entries emptied
   - the site's `scrub` settings applied
   - Perimetre Core's revalidation webhooks switched off
5. Runs the site's `.ddev/perimetre-post-pull.sh`, if there is one.
6. Copies the plugins and themes git doesn't track from the server. Tracked ones are never overwritten, and nothing local is deleted.

Media isn't copied.

## The local guard

`.ddev/php/perimetre.ini` loads `.ddev/perimetre/guard.php` before every PHP request, web and WP-CLI:

- **Outgoing HTTP from WordPress is blocked** (`WP_HTTP_BLOCK_EXTERNAL`), except `*.wordpress.org` and `allowed_hosts`. If the site's `wp-config.php` defines these constants too, PHP warns that they're already defined.
- **Missing uploads redirect to `media_url`**, so pages show the real images without copying them.

Email already goes to DDEV's Mailpit.

## Limits

- Cloudways, or any host with SSH and WP-CLI. Nothing else is handled.
- No push: `ddev push` isn't supported.
- Only the host WordPress runs on is replaced. Sites with several domains (one per language, for example) handle the others in their post-pull hook.

## Developing the add-on

Test a change on a site with `ddev add-on get /path/to/ddev-perimetre`. Tests: `bats tests/test.bats` (needs bats-core, bats-assert, bats-file, bats-support). Release by creating a GitHub release; sites update with `ddev add-on update`.
