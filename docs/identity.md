# Identity

Kanidm runs on CT 212 (`id.puccia.org`) and is meant to replace PocketID and
LLDAP. It is not a drop-in replacement: identities, passkeys and OAuth clients
do not export from either, so the old containers keep serving until every
client has been re-registered here.

## Two planes

| What is decided | Where |
| --- | --- |
| who exists: name and mail address | `hosts/kanidm/default.nix`, applied at every deploy |
| credentials, passkeys, group membership | the `kanidm` command line on the host |

The provisioning tool creates and deletes the people it finds in that list, so
removing someone from the file and deploying deletes the account. It cannot set
passwords, and it cannot adopt a group it did not create: pointing it at a
built-in group (`idm_admins`, `idm_people_admins`) tries to create it and fails
with `409 Conflict`.

## The two administrator accounts

| Account | What it is for | sops key |
| --- | --- | --- |
| `admin` | system administration | `admin_password` |
| `idm_admin` | people and groups | `idm_admin_password` |

Both passwords are written by the provisioner from the store at every
activation, so changing them means changing the store and deploying. Reading
one, from the Mac:

```bash
SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt \
  nix run nixpkgs#sops -- -d --extract '["admin_password"]' hosts/kanidm/secrets.yaml
```

`sops` is not installed on the workstation, and on macOS it looks for the age
key under `~/Library/Application Support/sops/age/keys.txt`; the variable is
what makes the command work without either.

## The command line

There is no administration UI in 1.12: the browser only offers the user portal
(applications, profile, credential reset). Everything else happens here:

```bash
ssh -t root@10.0.46.212
kanidm login -D idm_admin
kanidm -D idm_admin person list
```

`-D` chooses the session when more than one account has logged in; without it
the tool asks. `kanidm logout -D admin` drops one.

## Inviting someone

```bash
kanidm -D idm_admin person credential create-reset-token mattia
```

It prints a single-use link (`https://id.puccia.org/ui/reset?token=…`) and its
expiry: one hour by default, `--ttl <seconds>` otherwise. There is no SMTP, so
the link is copied and handed over out of band. The person opens it, sets a
password and enrols a passkey.

Passkeys are bound to the domain. The link has to be opened on
`id.puccia.org`, not on an IP, or the credential is registered for the wrong
origin and will not be offered at login.

An account with no credentials exists but cannot authenticate: a person is
"created" only when that link has been used.

## Clients

OAuth2 clients are declared next to the people, in `provision.systems.oauth2`:

```nix
homebox = {
  displayName = "Homebox";
  # the redirect_uri, compared exactly — not the site root
  originUrl = "https://home.puccia.org/api/v1/users/login/oidc/callback";
  basicSecretFile = config.sops.secrets."hbox_oidc_secret".path;
  scopeMaps.idm_all_persons = [ "openid" "profile" "email" ];
};
```

The issuer an application has to use is per client:
`https://id.puccia.org/oauth2/openid/<name>`. Discovery lives under it, so
pointing an app at that URL is enough.

## Groups and locks

Groups that describe who may use a service belong in the repository, in
`provision.groups`, together with their members; a declared group is emptied
when a member disappears from the list. Built-in groups are managed from the
command line instead:

```bash
kanidm -D idm_admin group add-members media_admin mattia
kanidm -D idm_admin person validity expire-at --help   # lock or unlock
kanidm -D idm_admin person delete                      # or drop it from the repo
```

`admin` was added to `idm_people_admins` on purpose, so either account can
issue a reset. Without that membership the reset fails with
`500 NotAuthorised`, which looks like a broken server and is only a missing
group.

## A client configured in its own database

Sometimes the OIDC provider is not a file. Beszel is built on PocketBase: its
providers live in the `users` collection of a SQLite database, so there is
nothing for Nix to declare beyond the Kanidm client itself.

| | |
| --- | --- |
| Kanidm client | `beszel`, secret `beszel_oidc_secret` in `hosts/kanidm/secrets.yaml` |
| Redirect URI | `https://beszel.puccia.org/api/oauth2-redirect` |
| Where the rest lives | `beszel_data/data.db`, `_collections.options` (`oauth2.providers`) |

The provider entry keeps the name `oidc2` (it identifies the
`_externalAuths` links) and points at:

| Field | Value |
| --- | --- |
| `authURL` | `https://id.puccia.org/ui/oauth2` |
| `tokenURL` | `https://id.puccia.org/oauth2/token` |
| `userInfoURL` | `https://id.puccia.org/oauth2/openid/beszel/userinfo` |
| `clientId` | `beszel` |
| `clientSecret` | the same value as `beszel_oidc_secret` |

`_params.settings.meta.appURL` is the public URL, and the `_externalAuths`
row of the existing user was moved from the old Pocket ID subject to
Kanidm's (`mattia@id.puccia.org`), so the login lands on the account that
already exists instead of creating a second one.

The edit was made with `sqlite3` (from `nix shell nixpkgs#sqlite`) while the
service was stopped; PocketBase reads the database at start. The app's
`auth-methods` endpoint is the check:

```bash
curl -s https://beszel.puccia.org/api/collections/users/auth-methods \
  | jq '.oauth2.providers[0].displayName'
```
