# road-secrets Specification

**Version:** 2.0 (draft)
**Date:** 2026-12-18
**Repository:** `sql-runner`
**Status:** Not yet built. Version 1.10 is built. Spikes S1 to S3 are done (Section 12). Open questions are in Section 16.

---

## 1. Purpose

`road-secrets` is a per-user command-line tool that generates, stores and applies passwords for Oracle database users and ROAD app users. It also stores API keys.

It solves one problem. Once a password is saved in a SQLcl connection, SQLcl uses it but will not show it again. If nobody kept a copy, the password is lost. The tool generates passwords, keeps every one in the macOS Keychain where it can be read back, and keeps the copies in step.

It manages three kinds of credential:

- **Database users.** These are the users behind SQLcl saved connections, including a deploy user that dev schemas are reached through by proxy (Section 3, item 7). The tool changes the password in the database, stores it in the Keychain and re-saves every SQLcl connection that logs in as that user.
- **App users.** These are road-kit principals, the login users in an app's `ROAD_PRINCIPALS`. The tool stores the password in the Keychain, applies it through the app's existing `bin/set-principal-password.sh` and writes it into the app's `config/local.env`.
- **API keys.** These are keys issued by outside services, such as OpenAI. The tool does not generate them or apply them anywhere. It only stores the value it is given, so that scripts and Claude Code can read it with `get`.

Live and development credentials are treated the same way (Section 3, item 2).

The Keychain is the master copy. SQLcl's saved connections and each app's `config/local.env` are copies that the tool keeps up to date.

---

## 2. Scope

### 2.1 In scope

- Live, development and test databases and apps
- macOS on Apple silicon, running in a logged-in desktop session
- Unattended use by Claude Code running in the Claude desktop app on the same Mac
- Database users reached through SQLcl saved connections, including users that several saved connections share and proxy logins of the form `USER[SCHEMA]` (Section 3, item 7)
- App users set through `bin/set-principal-password.sh`
- API keys for outside services
- Several databases, each reached through its own wallet and TNS name
- The ADMIN user of any database

### 2.2 Out of scope

- iCloud sync, or sync of any other kind
- Export and import
- Linux, Windows and SSH-only sessions. An SSH session may be unable to read the Keychain. The tool must fail with a clear message in that case (Section 9.3).
- Changes to `bin/run-sql.sh`. The runner continues to use SQLcl saved connections exactly as it does today, and knows nothing about road-secrets or the Keychain.
- Changes to `bin/set-principal-password.sh`, and to the scripts that read `config/local.env`
- Creating a saved connection for a new proxied schema. Open question 4 in Section 16.

---

## 3. Background and constraints

These facts shaped the design. Do not change the design without revisiting them.

1. **SQLcl's saved-password store is only obfuscated.** Unattended connection by name requires an auto-login wallet. Any process running as the user can recover the password. The tool does not try to fix that. It treats SQLcl's store as a convenience copy.
2. **Anything stored here can be read by Claude Code (decided by Simon, 2026-12-17).** The Keychain cannot protect against processes running as the user, and unattended Claude Code runs must be able to read passwords. So no lock, prompt or production rule stands in the way. Live passwords are stored and changed exactly like development ones. A password that should be kept away from Claude is kept somewhere other than road-secrets. Each account should still have least privilege, and each API key a spending cap where the service allows one.
3. **Passwords must never appear on a command line.** Command-line arguments are visible through `ps` and land in shell history. This rule already governs `run-sql.sh` and `set-principal-password.sh`. It is why the tool is a compiled Swift binary that calls the Keychain API directly, and why it never shells out to `security add-generic-password -w`.
4. **Passwords must never reach a log.** `run-sql.sh` logs live under `logs/` and are tracked in git. The tool never runs password-bearing SQL through `run-sql.sh`. It drives SQLcl itself, with echo off, and scrubs SQLcl's output before showing it.
5. **The binary's identity must be stable.** Each Keychain entry carries an access list naming the programs that can read it without a prompt. macOS identifies a program by its code signature, and a byte-identical copy at another path is trusted too. The binary has an ad-hoc signature, so every rebuild gives it a new identity (Section 9.2). It lives at one fixed per-user path, outside every repository.
6. **ADMIN belongs to a database.** Claude Code sometimes needs ADMIN. Keeping ADMIN out of the tool would not stop that. It would only push the password into SQLcl's store or into a prompt. Each database can have one ADMIN entry (Section 5.5). Recovery from a mistake relies on Autonomous Database's automatic backups.
7. **Dev schemas are reached through one deploy user (road-atlas `D-10`).** A dev schema has no password of its own. A saved connection logs in as the database's deploy user and is let through to the schema, as `road_deploy[road_kit_dev]`. SQLcl stores that whole user string and the deploy user's password in each connection, so every schema's connection holds a copy of the same password. A password belongs to the database user, not to a connection, so changing it breaks every connection that logs in as that user. The tool therefore re-saves all of them, and keeps each one's proxy schema. On 2026-11-23, spike S2 found 162 of 197 saved connections logging in as `LIVEHUB_DEPLOY` this way.
8. **road-atlas is the source of truth for where things run.** `databases.conf` lists the databases. `environments.conf` gives each database's ORDS host. The tool reads both at run time and does not keep its own copy. It finds road-atlas at `$ROAD_ATLAS`, or else at `~/Projects/road-atlas`. If it needs road-atlas and cannot read it, it exits 6.
9. **`config/local.env` is where the test scripts read the app user's password (road-atlas `D-03`).** `get-test-token.sh`, `run-endpoint-tests.sh` and `run-browser-smoke.sh` read `ROAD_TEST_PASSWORD` from it. The tool does not change those scripts. It writes the new password into `config/local.env` in the same run that changes it, which is the "same sitting" rule `D-03` already states.
10. **Changing an app user's password logs it out everywhere (road-atlas `F-09`).** `set-principal-password.sh` updates `credentials_changed_at`, the global-logout epoch. Every live session for that user ends.

---

## 4. Layout

| Item | Location |
|---|---|
| Source (Swift package) | `sql-runner/tools/road-secrets/` |
| Installer | `sql-runner/bin/install-road-secrets.sh` |
| Installed binary | `~/.local/bin/road-secrets` |
| Keychain | The user's login keychain (Section 9.1) |
| Word lists | `sql-runner/tools/road-secrets/Resources/adjectives.txt` and `nouns.txt` |
| road-atlas (read only) | `$ROAD_ATLAS`, default `~/Projects/road-atlas` |
| This spec | `sql-runner/spec/road-secrets-spec.md` (called `road-secrets-spec-v1.md` until version 2.0) |

The project installer (`skills/sql-runner/scripts/install-sql-runner.sh`) must not copy `road-secrets` into target projects. It checks whether `~/.local/bin/road-secrets` exists. If it is missing, it prints a one-line pointer to `bin/install-road-secrets.sh` and carries on.

---

## 5. Keys

### 5.1 Format

Every entry is identified by one key string. Its first segment says the kind, and the rest says what the credential is for. There is no environment segment: live and dev entries are named alike.

| Kind | Key | Example | Label |
|---|---|---|---|
| Database user | `db/<database>/<USER>` | `db/roadkitdb/ROAD_DEPLOY` | `ROAD_DEPLOY on roadkitdb` |
| App user | `app/<database>/<app>/<USER>` | `app/roadkitdb/road-kit/ADMIN` | `ADMIN for road-kit on roadkitdb` |
| API key | `apikey/<owner>/<NAME>` | `apikey/shared/OPENAI` | `OPENAI API key for shared` |

| Segment | Rule |
|---|---|
| `database` | The database name (Section 5.6). Lowercase letters, digits and hyphens. |
| `app` | The app's repository name. Lowercase letters, digits and hyphens. |
| `owner` | The app that uses the API key, or `shared` if no single app owns it. Lowercase letters, digits and hyphens. |
| `USER`, `NAME` | The database user name, the app user's subject, or a name for the API key. Uppercase letters, digits and `_ . @ $ # -`. |

A key that breaks any rule is rejected with exit 2. Lowercase letters in `USER` or `NAME` are rejected, not converted. Each entry therefore has exactly one spelling, which the approval rules in Section 11 rely on.

The label is what people read. `list` prints it (Section 7.2), and ClipGrid shows it.

### 5.2 Mapping to the Keychain

Each key is stored as one generic-password item in the user's login keychain:

| Keychain attribute | Value |
|---|---|
| Service | `road-secrets/` followed by the key without its last segment, such as `road-secrets/db/roadkitdb` |
| Account | The key's last segment, such as `ROAD_DEPLOY` |
| Label | The label from Section 5.1 |
| Comment | `set <YYYY-MM-DD>` |
| Generic attribute | JSON metadata (Section 5.3) |

**Entries under version 1 names.** Items made by versions 1.x have services that begin `road/` or `road-previous/`, with keys of the form `road/<app>/<env>/<kind>/<NAME>`. Version 2.0 still reads them, so no password is lost (Section 5.8).

### 5.3 Metadata

Each entry carries a small JSON document.

For a database user:

```json
{ "set_at": "2026-11-22T00:20:00Z", "db": "roadkitdb",
  "sqlcl_connections": ["road_kit_rk"],
  "wallet": "/Users/simon/Projects/Wallets/Wallet_RoadkitDB.zip", "tns": "roadkitdb_medium" }
```

For an app user:

```json
{ "set_at": "2026-11-22T00:20:00Z", "env": "dev", "project": "/Users/simon/Projects/road-kit",
  "ords_url": "https://example-roadkitdb.adb.uk-cardiff-1.oraclecloudapps.com/ords" }
```

For an API key:

```json
{ "set_at": "2026-11-28T10:00:00Z", "note": "OpenAI, project road-dev, spend cap $20" }
```

| Field | Meaning |
|---|---|
| `db` | The database name, derived from `tns` (Section 5.6). It always equals the key's `database` segment. |
| `sqlcl_connections` | Every SQLcl saved connection that logs in as this user on this database, found by discovery (Section 7.4, step 4). Recorded for information. Discovery runs again on every `set`, `sync` and `check`. |
| `wallet` | The wallet for that database: preferably the wallet zip, or else a wallet directory. Every SQLcl connect the tool makes with an explicit user and password uses `conn -cloudconfig` with this wallet (Section 8.1). |
| `tns` | The TNS name (the alias in the wallet's `tnsnames.ora`) |
| `env` | The environment name passed to the app's `bin/set-principal-password.sh --env`, such as `dev` or `prod`. It picks the app's connection. It is not part of the key. |
| `project` | The app's project root, where `config/local.env` lives |
| `ords_url` | The ORDS base URL for the app user's database |
| `note` | Optional free text about an API key, such as its service and account. Never the key's value. |

All of these are supplied or derived the first time a key is added and reused afterwards. Several databases are therefore supported with no shared configuration file of the tool's own.

### 5.4 Previous values

For database and app users, while a change is in progress, the old password is kept as a separate item:

- Service `road-secrets-previous/` followed by the key without its last segment, same account.

The previous item is deleted once the change succeeds. `list` hides previous items unless given `--all`.

### 5.5 One ADMIN entry per database

ADMIN belongs to a database, so its key is `db/<database>/ADMIN`. Each database can have only one, and `--via-admin` (Section 7.4) finds it without ambiguity.

### 5.6 Database names

The database name is the TNS name with its service suffix (`_high`, `_medium`, `_low`, `_tp` or `_tpurgent`) removed. It must match a `db` line with status `active` in road-atlas's `databases.conf`. Otherwise `add` exits 2. This is the same name road-atlas uses in `environments.conf`.

### 5.7 Production guard

Removed in 2.0. Live passwords are stored and changed like any other (Section 3, item 2).

### 5.8 Entries under version 1 names

An item whose service begins `road/` or `road-previous/` is a version 1 entry.

- `list` prints it, with its version 1 key and the label `<old label> (old name: rename it)`.
- `get` and `copy` work on it, so ClipGrid and scripts keep working until it is renamed.
- `rename` moves it to a version 2 name (Section 7.10a).
- Every other command refuses a version 1 key with exit 2 and points to `rename`.

---

## 6. Password generation

### 6.1 Format

```
Adjective.Noun.nnn
```

For example, `Brave.Otter.042`.

- `Adjective` and `Noun` are chosen at random from the word lists, using the system's secure random generator (`SecRandomCopyBytes`). Each word starts with a capital letter and continues in lowercase.
- `nnn` is a random integer from 0 to 999, always written as three digits with leading zeros.
- If the password contains the user name or subject (ignoring case), generate another.

### 6.2 Word lists

- Two plain-text files, one word per line: about 1,000 adjectives and about 2,000 nouns.
- Common, everyday words of 4 to 8 letters, using letters only. Words that are offensive, easily misspelt or have more than one common spelling are excluded.
- The lists are part of the source and are reviewed by a person before the first release.

### 6.3 Why this format passes

Autonomous Database requires 12 to 30 characters, at least one uppercase letter, one lowercase letter and one digit, no double quotes, and no user name. With words of 4 to 8 letters, every password is 13 to 21 characters long. The capital letters, lowercase letters and digits are always present.

Oracle requires a password containing characters other than letters, digits, `_`, `$` and `#` to be double-quoted in SQL. The tool always quotes passwords, in `alter user` and in `conn`. Spike S2 confirmed that SQLcl's `conn` and `-savepwd` accept a password containing dots, quoted or unquoted.

The format contains no single quote, so it can be written single-quoted into `config/local.env` without escaping.

### 6.4 Strength

With the list sizes above there are about 2 billion possible passwords, or about 31 bits of randomness. This is a deliberate trade for typing convenience. Live passwords now use the same format. Guessing online is limited by the database's failed-login lockout. Whether live passwords should be longer is open question 3 in Section 16. Do not reuse this generator for anything else.

---

## 7. Commands

Every everyday command (`set`, `sync`, `get`, `copy`, `check` and `delete`) takes exactly one argument: the key, written exactly as `list` prints it. Any key printed by `list` can be pasted after one of these commands. They work from any folder, and an existing key needs no other options. A new entry is created with `add`, which takes the key's parts as named arguments (Section 7.3). `rename` gives an entry a new key (Section 7.10a).

| Command | Purpose |
|---|---|
| `init` | Check that the tool can use the login keychain |
| `list [prefix] [--all]` | List keys and labels. Never shows passwords. |
| `add --kind <db\|app\|apikey> [parts] [details]` | Create a new entry and set its first password, or store an API key |
| `set <key>` | Generate a new password for an existing entry and apply it everywhere. For an API key, replace the stored value. |
| `sync <key>` | Push the Keychain password into every copy: SQLcl for a database user, `config/local.env` for an app user. Nothing for an API key. |
| `get <key>` | Print the password to standard output |
| `copy <key>` | Put the password on the clipboard |
| `generate` | Print a new password. Stores nothing and changes nothing. |
| `check <key>` | Prove the stored password works. Nothing for an API key. |
| `delete <key> [--yes]` | Remove the entry and any previous item |
| `rename <old-key> <new-key>` | Give an entry a new key, keeping its password. Changes nothing else. |
| `version`, `--version` | Print the version, the commit it was built from and the build time |

### 7.1 `init`

`init` creates nothing permanent. It writes, reads and deletes a test item, service `road-secrets-init-check`, in the login keychain. The item's access list names the binary, as for every item (Section 9.1). If all three steps succeed, it prints `road-secrets: login keychain OK` and exits 0. Otherwise it exits 4, with the message from Section 9.3 where that applies.

`init` can be run any number of times. There is no dedicated keychain. Spike S1 showed that after a rebuild, a dedicated keychain asks for its own password, which nobody knows (Section 12).

### 7.2 `list [prefix] [--all]`

Prints one line per entry, sorted by key:

```
db/roadkitdb/ROAD_DEPLOY	2026-12-17	ROAD_DEPLOY on roadkitdb
app/roadkitdb/road-kit/ADMIN	2026-12-17	ADMIN for road-kit on roadkitdb
```

The fields are key, date set and label, separated by tabs. A prefix narrows the output. For example, `list db/roadkitdb` shows only RoadkitDB's database users, and `list app/roadkitdb` its app users. `--all` also shows previous items, marked `(previous)`. Version 1 entries are listed too (Section 5.8).

**This output is an interface.** ClipGrid's password panel runs `list` and then `copy` on the key of the line chosen, so the format must stay stable:

- One line per entry, on standard output, sorted by key, with nothing else on standard output.
- Exactly three fields separated by a tab: the key exactly as other commands accept it, the date set as `YYYY-MM-DD`, and the label (Section 5.1).
- The same format for every kind.
- Only with `--all`, a previous item adds a fourth field, `(previous)`.
- Never a password or API key value.

ClipGrid shows the label and passes the key back unchanged. It must not take the key apart. Version 2.0 changes the key and the label, so ClipGrid must change with it (Section 11).

### 7.3 `add`

`add` creates an entry that does not exist yet, then sets its first password. It never asks a question, so it can run unattended.

Arguments:

- `--kind <db|app|apikey>` is required, and the tool never guesses it.
- **For a database user:** `--db <database>` and `--name <USER>` make the key. `--connection <name>`, `--wallet <zip|dir>` and `--tns <name>` are all required. They name one SQLcl saved connection that logs in as the user, the wallet and the TNS name. The database name derived from `--tns` (Section 5.6) must equal `--db`, or `add` exits 2. Optional: `--via-admin` (Section 7.4, step 7) and `--yes` (Section 7.4, step 4).
- **For an app user:** `--db <database>`, `--app <app>` and `--name <USER>` make the key. `--env <env>` is required: the environment name the app's `set-principal-password.sh` takes, such as `dev` or `prod`. Optional: `--project <path>` (Section 7.5) and `--ords-url <url>`. If `--ords-url` is absent, the tool derives it from road-atlas: the `host` line for the key's database gives `<host>/ords`. If road-atlas has no host for that database, the URL is left unset.
- **For an API key:** `--owner <owner>` and `--name <NAME>` make the key. `--note <text>` is optional. It is stored in the metadata (Section 5.3). It must not hold the value.

The parts are checked by the rules in Section 5.1. Options that belong to another kind are refused (exit 2).

Steps:

1. Build the key from the parts and validate it (Section 5.1).
2. If an entry for the key already exists, exit 2 with a message that points to `set <key>`.
3. **For a database user:**
   - Without `--via-admin`, read the user's current password from standard input. When standard input is a terminal, first print `Current password for <label> (input hidden): ` to standard error, read with echo off, then print a newline to standard error. When it is not a terminal, print nothing, so that the password can be piped in. If standard input is empty, exit 2 with a message suggesting `--via-admin`. This is also how the ADMIN entry for a database is first adopted.
   - Then follow Section 7.4 from step 1, using the details given.
4. **For an app user:** follow Section 7.5 from step 1.
   **For an API key:** follow Section 7.5a.
5. On success, print the key on standard output, as `list` would print it. Progress and warnings go to standard error.

### 7.4 `set` for a database user

`set <key>` takes only the key. The connection, wallet and TNS name come from the entry's metadata. If there is no entry, exit 3 with a message that points to `add`.

Options, for an existing key:

- `--via-admin`: change the password as ADMIN on the same database (step 7). Use it when the stored password no longer works.
- `--yes`: proceed without confirmation when more than one saved connection will be re-saved (step 4).

Steps:

1. **Resolve the connection.** For `set`, take it from the entry's metadata. For `add`, take it from the arguments. Check that the wallet (a zip or a directory) exists and that its `tnsnames.ora` contains the TNS name. Derive the database name (Section 5.6).
2. **Read the connection details.** Run `connmgr show <name>` in SQLcl and parse the user name and connect string. The login user is the part before any `[`, so `LIVEHUB_DEPLOY[AV_ACC]` logs in as `LIVEHUB_DEPLOY`. SQLcl keeps user names as they were typed, often in lowercase (`livehub_deploy[av_acc]`), so compare ignoring case. If the login user does not match the key's `USER`, exit 2.
3. **Apply the one-per-database rule** for an ADMIN key (Section 5.5).
4. **Discover every connection that logs in as this user.** Run `connmgr list -flat`, then `connmgr show` for each saved connection, in one SQLcl session (Section 8.2). Keep every connection whose login user equals `USER`, ignoring case, and whose connect string resolves to the same database name, whatever its service suffix or proxy schema. Print the number of connections and their names. If there is more than one and `--yes` is absent:
   - `set` asks for confirmation when standard input is a terminal, and otherwise exits 2.
   - `add` never asks, so it exits 2.
5. **Find the old password.** Without `--via-admin`, `set` uses the entry's current password, and `add` uses the one read from standard input.
6. **Store the new value first.** Generate a password. Copy the current entry (if any) to the previous item. Write the new password to the current entry.
7. **Change the password in the database.** Drive SQLcl through standard input, with echo off:
   - **Default (self-change):** connect directly as the user with the old password: `conn -cloudconfig <zip> <USER>/"<old>"@<tns>` (Section 8.1). Then run `alter user <USER> identified by "<new>" replace "<old>";`. The tool does not use `conn -name <connection>` here, because a proxy connection would log in as its proxy schema, not as `USER`.
   - **With `--via-admin`:** find the entry `db/<database>/ADMIN`. If there is none, exit 2 with a message saying the ADMIN entry for this database must be added first. Connect as ADMIN to that entry's TNS name with `conn -cloudconfig`, using its wallet (Section 8.1). Then run `alter user <USER> identified by "<new>";`. This is how an account whose password has been forgotten is adopted. It works because ADMIN does not need the old password. `--via-admin` cannot be used on the ADMIN entry itself.
8. **On failure:** restore the current entry from the previous item, or delete it if there was none. Show the scrubbed SQLcl error and exit 5.
9. **Re-save every discovered connection** with the new password, in one SQLcl session, keeping its user, proxy schema and TNS name. Use the method in Section 8.1, then run `connmgr test` on each. If any re-save fails, keep the Keychain entry, because the database already has the new password. List the connections that failed, tell the user to run `sync` and exit 5.
10. **Finish.** Delete the previous item, update the metadata and print a one-line success message naming how many connections were re-saved. Never print the password.

### 7.5 `set` for an app user

`set <key>` takes only the key. If there is no entry, exit 3 with a message that points to `add`.

**The project folder.** `set`, `sync` and `check` for an app user find the app's project root in this order, so that they work from any folder:

1. `--project <path>`, if given. This is an optional override, and the path is stored for next time.
2. The `project` stored in the entry's metadata.
3. `$ROAD_PROJECTS/<app>`, if `ROAD_PROJECTS` is set.
4. `~/Projects/<app>`.

`add` uses the same order, without step 2. The ORDS URL and the environment name come from the metadata.

Steps:

1. Confirm that the project root's directory name matches the key's `app`, and that `bin/set-principal-password.sh` exists there. Otherwise exit 2, naming the folder tried and suggesting `--project`.
2. Print a one-line warning that every live session for this user will end (Section 3, item 10).
3. Generate a password. Copy the current entry (if any) to the previous item. Write the new password to the current entry.
4. Run `bin/set-principal-password.sh --env <env> --subject <USER>` from the project root, with `<env>` from the metadata. Write the password to its standard input twice, each followed by a newline. The script reads a password and then a confirmation. Spike S3 confirmed that this works when standard input is not a terminal. The environment is passed through, so a live run that the app's `run-sql.sh` guards with `ALLOW_PROD_SQL` needs that variable set by whoever runs `road-secrets`.
5. If the script exits non-zero, restore the current entry from the previous item (or delete it), show the script's output and exit 5.
6. **Update `config/local.env`** (Section 7.12).
7. Delete the previous item and print a one-line success message.

### 7.5a API keys: `add` and `set`

An API key entry holds a value supplied by the user. The tool never generates, rotates or applies it.

**Reading the value.** `add` and `set` read the value from standard input, never from an argument:

- When standard input is a terminal, first print `Paste value for <label> (input hidden): ` to standard error, read one line with echo off, then print a newline to standard error. When it is not a terminal, print nothing, so the value can be piped in.
- Read all of standard input. Remove one trailing newline (`\n`, or `\r\n`) if there is one. Remove nothing else, so spaces and other characters are kept exactly.
- If nothing is left, exit 2 and change nothing.

**`add`:** store the value as a new entry, with metadata `set_at` and, if given, `note`. Print the key on standard output.

**`set <key>`:** replace the stored value with the one read from standard input, and update `set_at`. Keep the `note`. This is how an API key is rotated by hand, after a new key has been issued by the service. There is no previous item, because there is nothing else to change.

Neither command contacts the service or tests the key.

### 7.6 `sync <key>`

For a database user, it discovers the connections again (Section 7.4, step 4), re-saves each with the Keychain password using the method in Section 8.1, then runs `connmgr test` on each and reports any that fail.

For an app user, it updates `config/local.env` (Section 7.12), in the project folder found as in Section 7.5.

For an API key, it prints `nothing to sync for apikey` and exits 0.

Use `sync` on a new Mac, after reinstalling SQLcl, after adding a saved connection for a user the tool already manages, or after a `set` that ended with a copy failing.

### 7.7 `get <key>`

Prints the password or API key followed by a newline, and nothing else, to standard output. This is for scripts and test runners. Exit 3 if the key does not exist. It also accepts a version 1 key (Section 5.8).

### 7.8 `copy <key>`

Puts the password or API key on the general pasteboard using `NSPasteboard`, as one item holding two types: the value as a plain string, and the empty marker type `org.nspasteboard.ConcealedType`. Clipboard managers that follow the nspasteboard.org convention then do not record or show the value. This applies to every kind. Prints `copied <label>` to standard error. It is useful only at the Mac itself, or from a device sharing its clipboard through the same Apple ID. It also accepts a version 1 key (Section 5.8).

### 7.8a `generate`

Prints one new password in the format of Section 6.1, followed by a newline, and nothing else, to standard output. It takes no arguments and exits 0. Any argument is a usage error (exit 2).

`generate` stores nothing and changes nothing. It does not use the Keychain, road-atlas, SQLcl or any database, so it works over SSH and with no Keychain available. It is for passwords that are set by other means, such as by hand or by a script. Each run prints a different password.

Because the tool is not told which user the password is for, it cannot apply Section 6.1's rule against a password that contains the user name. With random words, a clash is unlikely, and Autonomous Database rejects such a password when it is set.

### 7.9 `check <key>`

**For a database user,** it runs two checks and reports each one:

1. Connect through SQLcl as `<USER>` to the entry's TNS name with `conn -cloudconfig`, using the Keychain password and the entry's wallet. Then run `select 1 from dual`. This proves the Keychain copy works.
2. Discover the connections again and run `connmgr test` on each. This proves SQLcl's copies work. Report the number that pass and name any that fail.

**For an app user,** it runs two checks:

1. Call the scaffold login endpoint:
   - URL: `<ORDS base>/<API_BASE_PATH>/jwt-auth/login`
   - `<ORDS base>` comes from the entry's `ords_url` metadata
   - `API_BASE_PATH` comes from the project's `road.config`
   - Method `POST`, content type `application/json`, with a body carrying the subject and password. Read `jwt_scaffold_auth_api.authenticate_json` in road-kit to confirm the field names.
   - Use `URLSession`. The password then never appears in an argument list.

   A 200 response containing `access_token` passes. A 404 means the scaffold login is not deployed. That happens when the app is configured for external OIDC (an outside identity provider such as Auth0). Report that and exit 5. If the entry has no `ords_url`, report "skipped: no ORDS URL stored for this key".
2. If `config/local.env` names this user (Section 7.12), confirm that its `ROAD_TEST_PASSWORD` equals the Keychain password, without printing either.

**For an API key,** it prints `nothing to check for apikey` and exits 0. The tool cannot tell whether a key still works without calling the service.

### 7.10 `delete <key> [--yes]`

Removes the entry and any previous item. Asks for confirmation unless `--yes` is given. It changes nothing in the database, in SQLcl or in `config/local.env`.

### 7.10a `rename <old-key> <new-key>`

Gives an existing entry a new key. The password stays exactly as it is. `rename` changes nothing in any database, SQLcl connection, app or `config/local.env`, and runs no SQLcl. It takes no options other than `--ords-url <url>`, described below.

`<old-key>` may be a version 1 key (Section 5.8) or a version 2 key. `<new-key>` must be a version 2 key.

Rules, each refused with exit 2 and changing nothing:

- `<old-key>` must exist (otherwise exit 3), and `<new-key>` must not.
- The kind must stay the same. A version 1 `principal` key becomes an `app` key.
- The last segment, the user or name, must stay the same.
- For a database user, the new key's database must equal the `db` stored in the entry's metadata.
- For an app user, the new key's app must equal the old key's app.
- There must be no previous item for `<old-key>`. If there is one, a change did not finish: run `sync` on the old key first, or delete the previous item.

Steps:

1. Read the old entry's password and metadata.
2. Build the new metadata from the old:
   - Keep `set_at` and every other field, except as below.
   - For a version 1 app user, add `env`, taken from the old key's `env` segment.
   - For an app user, set `ords_url` from `--ords-url` if given. Otherwise derive it from road-atlas for the new key's database, as `add` does. If road-atlas has no host for that database, keep the stored URL and print a warning. If the URL changes, print the old and new URLs.
3. Write the new entry, with the new label and the old comment. Read it back and confirm the password matches.
4. Delete the old entry.
5. Print the new key on standard output, as `list` would print it.

If step 3 fails, delete the new entry if it was written and exit 4. The old entry is untouched until step 4.

### 7.11 Exit codes

| Code | Meaning |
|---|---|
| 0 | Success |
| 2 | Invalid usage or invalid key, including a version 1 key where only a version 2 key is accepted |
| 3 | Key not found |
| 4 | Keychain error, including Keychain unavailable |
| 5 | Database, SQLcl, endpoint or `config/local.env` error |
| 6 | road-atlas cannot be read when it is needed |

### 7.12 Updating `config/local.env`

`config/local.env` names the test user in `ROAD_TEST_USERNAME`, which defaults to `ADMIN` when unset or commented out.

- If `<project>/config/local.env` does not exist, print a pointer to `config/local.env.example` and the `D-03` rule, and change nothing. This is not a failure.
- If it exists and its test user is not `USER`, change nothing.
- Otherwise replace the value on the `export ROAD_TEST_PASSWORD=` line with the new password, single-quoted. If there is no such line, append one. Keep the file's permissions and every other line. Write to a temporary file in the same directory and rename it over the original.
- Before writing, confirm that `config/local.env` is ignored by git (`git check-ignore`). If it is not, refuse with exit 5. `D-03` records two repositories that once did not ignore it.
- If the write fails, keep the Keychain entry, because the user already has the new password. Tell the user to run `sync` and exit 5.

An app with entries on two databases has one `config/local.env`. Whichever entry was set or synced last is the one it holds. Open question 1 in Section 16.

---

## 8. Driving SQLcl

- Run SQLcl as a child process using `Process`. Write commands to its standard input. Never put a password in its argument list.
- The first lines written are `set echo off`, `set feedback on` and `set define off`. Feedback must stay on. Spike S2 showed that with `set feedback off`, a failed `conn` prints nothing at all, and SQLcl still exits 0.
- Capture standard output and standard error together. Before showing any output, replace every occurrence of the old or new password with `********`. When the ADMIN password is used, replace that as well. Any API key value the tool handles is replaced in the same way, in every message it prints.
- Use `$SQLCL_BIN` if it is set. Otherwise use `sql` from `PATH`. Pass the environment through. Do not set `TNS_ADMIN` (Section 8.1).
- Run `show user` after every `conn`. If it does not report the expected user, the connect failed, even if nothing else says so.
- Treat any of these as failure:
  - an `ORA-` or `SP2-` line
  - a `Connection failed` line
  - an `already exists` line
  - a wrong user from `show user`
  - a non-zero exit

  This follows the run-sql spec, which counts SQLcl session errors as failures even when the exit code is 0.
- Run discovery and re-saving for many connections in one SQLcl session, not one process per connection.

### 8.1 Connecting and re-saving

Spike S2 tried two ways of giving SQLcl a database's wallet. Setting `TNS_ADMIN` to a wallet directory under `~/.dbtools/connections/` did not use the wallet: every connect retried for about 65 seconds, then failed with `ORA-12529`. `conn -cloudconfig <wallet.zip>` worked at once. The tool therefore uses `-cloudconfig` for every connect that gives a user and password:

```
conn -cloudconfig <zip> <login>/"<password>"@<tns>
conn -cloudconfig <zip> -save <name> -savepwd -replace <login>/"<password>"@<tns>
```

- `<login>` is the user as `connmgr show` gives it, including any proxy schema, such as `road_deploy[road_kit_dev]`. The proxy schema survives the re-save.
- Always pass `-replace`. Without it, re-saving an existing name prints `A connection named <name> already exists`, saves nothing and exits 0.
- A re-save rewrites the connection from these arguments. Re-save the connections for one database at a time, with that database's wallet.
- If the entry's `wallet` is a directory, zip it at the start of the run. Put the zip in a new private temporary directory (mode 0700, file mode 0600) outside every repository, and delete it on exit.
- After re-saving, run `connmgr test` on each connection in one session.
- A saved connection used by name (`conn -name <connection>`, or `connmgr test`) keeps using its own stored wallet.

Measured in spike S2 on roadkitdb: re-saving 17 proxy connections in one session took 7.6 seconds, or about 0.44 seconds each. `connmgr test` on all 17 took 4.7 seconds. At that rate, re-saving quoratedb's 145 `LIVEHUB_DEPLOY` connections takes about 64 seconds.

### 8.2 Discovery

`connmgr list -flat` prints one name per line. `connmgr show <name>` prints `Name:`, `Connect String:` and `User:` lines, and both parse reliably. In spike S2, both commands for all 197 saved connections took about 3 seconds in one session.

---

## 9. Keychain access

### 9.1 Where items live

Every item is stored in the user's **login keychain**, which macOS unlocks at login. There is no dedicated keychain (Section 12, S1).

Every item the tool creates lists `~/.local/bin/road-secrets` as its only trusted program. Reads by the tool then raise no prompt. Other programs, including the `security` command-line tool, get a prompt. `list` reads only attributes, so it never raises a prompt.

### 9.2 Rebuilds

The binary has an ad-hoc signature, so each rebuild changes its identity. After a rebuild, the first read of each item raises an "Always Allow" prompt on the Mac's screen. Expect one prompt for each item read, not one in all. The user clicks Always Allow, and later reads of that item raise no prompt. Because the items are in the login keychain, the prompt asks at most for the user's own login password, never for a password nobody knows.

`rename` reads the old item, so it can raise this prompt once for each entry it moves. The new item it writes trusts the binary that wrote it, so later reads raise none.

This is accepted. The installer must print a warning to that effect. It must also say that the user should not rebuild just before leaving an unattended run.

### 9.3 Unavailable Keychain

Exit 4 with the message below if the Keychain refuses access without user interaction, for example in an SSH session. Treat both of these statuses that way:

- `errSecInteractionNotAllowed`
- `errSecAuthFailed` (-25293). Spike S1 showed that this is what a refused access-list check returns when no prompt can be shown, for example after a rebuild.

```
road-secrets: the Keychain is not available in this session. Run from the desktop session on this Mac.
```

---

## 10. Installer: `bin/install-road-secrets.sh`

1. Check for Swift (`swift --version`). If it is missing, tell the user to install Apple's Xcode Command Line Tools with `xcode-select --install`, then exit 1.
2. Build with `tools/road-secrets/scripts/build-release.sh`, which bakes in the commit and build time.
3. Create `~/.local/bin` if needed. Copy the binary there.
4. Check whether `~/.local/bin` is on `PATH`. If it isn't, print the line to add to `~/.zshrc`.
5. Check that road-atlas can be found (Section 3, item 8). If it can't, print how to set `ROAD_ATLAS`.
6. Run `road-secrets init`.
7. Print the rebuild warning from Section 9.2.
8. If `road-secrets list` shows any version 1 entries, print how many, and a pointer to `rename` and Section 15, item 1.

The script must pass the repository's `make lint` (`bash -n` and `shellcheck`).

---

## 11. Documentation and other repositories

- **sql-runner `README.md`:** update the "Passwords" section for the version 2 keys, `add`'s new options, `rename`, and live passwords. Remove "It refuses anything for production". Keep the advice that every stored API key should have least privilege and, where the service allows it, a spending cap.
- **`skills/sql-runner/SKILL.md`:**
  - When a script or test needs a password or API key, get it with `road-secrets get <key>` and pass it on through standard input or an environment variable. Never echo it, never write it to a file in a repository, and never ask the user for it.
  - Remove the rule against entries for `prod`.
  - Always call the tool as `road-secrets`, never by its full path, and always write keys exactly as `list` prints them. Create a new entry with `add`, never by guessing a key for `set`. Do not guess `--kind`.
  - Replace `add --app <app> --env <env> --kind <db|principal|apikey> --name <NAME>` with the three forms in Section 7.3.
  - Run `set` on an entry for a live database or app only when the user has asked for it in this session. It changes a live password, and for an app user it ends every live session.
- **Approval gate for ADMIN work:** unchanged. The README still documents these rules for the `ask` list in `~/.claude/settings.json`:

  ```json
  {
    "permissions": {
      "ask": [
        "Bash(bin/run-sql.sh --env admin *)",
        "Bash(./bin/run-sql.sh --env admin *)",
        "Bash(road-secrets get *ADMIN)",
        "Bash(road-secrets copy *ADMIN)",
        "Bash(*/road-secrets get *ADMIN)",
        "Bash(*/road-secrets copy *ADMIN)"
      ]
    }
  }
  ```

  `*ADMIN` still matches every ADMIN key, because the user is the key's last segment in every kind (Section 5.1). Claude Code's documentation says such rules are not a security boundary, because the same program can be called in other forms. The skill must therefore also tell Claude to always write `--env` as the first argument to `run-sql.sh`.
- **ClipGrid (`clip-tool`):** in `Sources/ClipGrid/RoadSecrets.swift` and `AppDelegate.swift`, stop taking the key apart. Show each entry's label from `list`, and pass its key unchanged to `copy`. When there are too many entries for one flat list, group them by the key's first two segments, such as `db/roadkitdb` or `app/roadkitdb`, shown as "roadkitdb database users" and "roadkitdb app users", with "API keys" for `apikey`. Version 1 entries go in a group of their own, "Old names". This ships with version 2.0, because version 2.0 breaks ClipGrid's current parsing (Section 7.2).
- **`../road-atlas`**, as required by `AGENTS.md`:
  - Amend `D-10`: decided. Dev schemas are reached through one deploy user per database, OCI IAM sign-in is not used, and road-kit was the first to use it on RoadkitDB (17 December 2026).
  - Add a ledger note that road-secrets 2.0 stores live passwords, and names entries by database and user.
  - For each adopted app, change the `secrets` column of its `env` line in `environments.conf` to name the version 2 key, for example `road-secrets app/roadkitdb/road-kit/ADMIN, copied to config/local.env`.

---

## 12. Spikes

The spikes were run on 2026-11-23. The full results are in `docs/journal/2026-11-23.md` on the `spike/road-secrets` branch, and the spike code is in `tools/road-secrets/Spikes/` on that branch.

**S1. Dedicated keychain mechanics: failed, so the login keychain is used.** The deprecated APIs (`SecKeychainCreate`, `SecAccessCreate`) worked on macOS 27.3. Creating the keychain, unlocking it and every item operation passed, and reads from a Claude Code session in the desktop app raised no prompt. But after a rebuild, macOS asked for the dedicated keychain's own password. That password is random and held only in the login keychain, so nobody could answer the prompt. The tool therefore uses the login keychain, and `init` only checks access (Sections 4, 7.1 and 9).

**S2. Re-saving SQLcl connections: passed with `-cloudconfig`.**

- Setting `TNS_ADMIN` to a wallet directory failed with `ORA-12529`. `conn -cloudconfig <zip> -save <name> -savepwd -replace` works (Section 8.1).
- Dotted passwords work quoted and unquoted. Proxy schemas survive a re-save, and `connmgr test` passes.
- With `set feedback off`, a failed connect prints nothing and exits 0, so feedback stays on and every connect is checked with `show user` (Section 8).
- No password appeared in SQLcl's output, in its history or in any file written during the run.
- Discovery parses reliably. User names are stored as typed, often in lowercase.
- The timings and counts are in Sections 3.7, 8.1 and 8.2.

**S3. Piping into `set-principal-password.sh`: passed.** The script accepted the password twice on standard input when standard input was not a terminal. A login with `bin/get-test-token.sh` then succeeded.

---

## 13. Tests

- **Unit tests (`swift test`):**
  - Keys: parsing and validation of all three version 2 forms, the rejection of lowercase users and names, the label for each kind, Keychain attribute mapping, and recognising version 1 keys and services.
  - `add`: argument validation for each kind, `--db` not matching the database derived from `--tns` (exit 2), `--env` required for an app user, ORDS URL derived from the database's `host` line, `add` on an existing key, and ADMIN key naming.
  - `set` on a missing key, project-folder derivation, database-name derivation, the road-atlas reader against fixture files (including a missing file, exit 6), and login-user parsing of `USER[SCHEMA]`.
  - No production refusal: `add` and `set` accept a user that a `prod` line in `environments.conf` names, and an ADMIN entry for a database that serves production.
  - `rename`: a version 1 `db` key to `db/<database>/<USER>`, a version 1 `principal` key to `app/<database>/<app>/<USER>` with `env` added from the old key, a version 1 `apikey` key to `apikey/<owner>/<NAME>`, the password unchanged, the old item gone, the ORDS URL re-derived and printed when it changes, `--ords-url` overriding it, and each refusal in Section 7.10a changing nothing.
  - Version 1 entries: `list` shows them with the "old name" label, `get` and `copy` work, and `set`, `sync`, `check` and `delete` refuse them with exit 2.
  - Password generation (run 10,000 generations and check length, character classes, the three-digit number and the user-name rule), `generate` (prints exactly one line, which matches `Adjective.Noun.nnn`, exits 0, and exits 2 when given an argument), and word-list validation (letters only, 4 to 8 letters, no duplicates).
  - `config/local.env` rewriting against fixtures (line present, line absent, commented `ROAD_TEST_USERNAME`, other user), output scrubbing, the concealed marker on `copy`, and the `list` format for every kind (Section 7.2).
  - API keys: import from standard input, empty standard input (exit 2), removal of exactly one trailing newline, `--note` stored and the value never in metadata, `set` replacing the value, `check` and `sync` as no-ops that exit 0, and the value scrubbed from output.
- **Integration checklist (manual, recorded in `docs/journal/`):**
  1. `init` succeeds, and a second `init` succeeds too. Neither leaves an item behind.
  2. `rename` the four version 1 entries that exist on 2026-12-18 (Section 15, item 1). `get` on each new key returns the same password as `get` on the old key did beforehand. `list` shows no version 1 entries afterwards.
  3. `check db/roadkitdb/ROAD_DEPLOY` passes both checks, including `connmgr test` on `road_kit_rk`.
  4. `add` RoadkitDB's ADMIN, piping its current password on standard input. Rotate it with `set`, then run `check`. All succeed.
  5. `add --via-admin` adopts a database user on RoadkitDB. `check` passes both checks.
  6. A second `set` (self-change) rotates a password, then `check` passes.
  7. `set --via-admin` against a database whose ADMIN entry holds a wrong password fails, and the Keychain entry is restored.
  8. `add` for a key that exists exits 2. `set`, `sync` and `check` for a key that does not exist exit 3. `add` for a database user with empty standard input and no `--via-admin` exits 2.
  9. `set` for a user with several connections, with standard input not a terminal and no `--yes`, exits 2 and changes nothing.
  10. `sync` after deleting and recreating a SQLcl connection restores it.
  11. `set` on road-kit's app user, run from a folder outside road-kit, updates `config/local.env`, `check` passes against the ORDS endpoint, and `bin/get-test-token.sh` then works.
  12. `get` from a script in a Claude Code session runs with no prompt.
  13. After a rebuild, the first `get` of an item raises one "Always Allow" prompt, which asks for nothing the user does not know. After Always Allow, a second `get` raises none.
  14. `list`, `copy` and `delete` behave as specified, and ClipGrid shows the labels and copies the right password.
  15. `ps` during `set` shows no password in any argument list.
  16. `add` a throwaway API key from standard input, `get` it back unchanged, replace it with `set`, then `delete` it.

No item in this checklist changes a live password. Changing one is done only when Simon asks for it.

---

## 14. Build order

1. Key parsing and labels for version 2, with recognition of version 1 keys, and unit tests
2. Removal of the production guard, and the road-atlas reader reduced to databases and hosts
3. `add`'s new arguments, and `env` in app-user metadata
4. `rename`
5. `list`, `get` and `copy` for version 1 entries, and the refusals in other commands
6. Installer step 8
7. ClipGrid
8. README, skill and road-atlas updates
9. Integration checklist

---

## 15. Operating notes

These are not part of the build.

1. **Rename the existing entries first.** On 2026-12-18 there are four, all under version 1 names. Their stored ORDS URLs say which database three of them sign in to, but the road-kit one may be wrong, so check each before renaming:

   | Version 1 key | Version 2 key |
   |---|---|
   | `road/roadkitdb/dev/db/ROAD_DEPLOY` | `db/roadkitdb/ROAD_DEPLOY` |
   | `road/road-kit/dev/principal/ADMIN` | `app/<database>/road-kit/ADMIN`. Its stored ORDS URL points to quoratedb, but road-kit now develops on roadkitdb. Confirm which before renaming. |
   | `road/road-tracker/dev/principal/ADMIN` | `app/quoratedb/road-tracker/ADMIN`, the live road-tracker |
   | `road/road-tracker/dev/principal/SIMON` | `app/quoratedb/road-tracker/SIMON`, the live road-tracker |

   The two road-tracker entries were stored as `dev` before road-tracker's live and dev copies were told apart. `rename` keeps `dev` as their `env`. If they are the live users, change `env` in a later step (open question 2).
2. **Adopt a database's ADMIN once.** Run `add --kind db --db <database> --name ADMIN` with the ADMIN connection's `--connection`, `--wallet` and `--tns`, and give the current ADMIN password once on standard input. If it has been forgotten, reset it in the OCI console first. Other users on that database can then be added with `--via-admin`.
3. **Rotate an app user when no one is relying on a live session for it.** Every session for it ends. For a live app, that includes real users.

---

## 16. Open questions

1. **One `config/local.env` for an app on two databases.** road-tracker has a live copy on quoratedb and a dev copy on roadkitdb, and one `config/local.env`. `set` or `sync` on either entry overwrites `ROAD_TEST_PASSWORD` for both. Decide whether an app-user entry should name its own env file, or whether only one entry per app writes it.
2. **Changing an entry's details.** `rename` changes the key and the ORDS URL only. There is no command to change `env`, `project` or a database user's connection details. If one is needed, it would be an `edit` command, decided separately.
3. **Live passwords and the password format.** About 31 bits (Section 6.4) was chosen for dev and test. The format stays for now. Decide whether live entries should use a longer form, such as three words.
4. **Creating proxy connections.** A new proxied schema needs a saved connection, `deploy_user[schema]`, holding the deploy password. road-secrets keeps those connections in step once they exist, but cannot create one, so road-kit used its own script, `admin/setup-road-kit-dev-login.sh`. A command for this is the next likely change.
5. **Two installs of one app on one database.** The app-user key holds one app per database. If an app were ever installed twice on the same database, both installs' users would share keys. Nothing does this today.
6. **Open item for road-kit, not this tool.** road-kit's `bin/get-test-token.sh` puts the password in curl's `-d` argument, which `ps` can show while curl runs. road-kit should send the body on standard input instead, with `--data @-`. This tool's own `check` uses `URLSession` and is not affected (Section 7.9).

---

## Changes in 2.0

- **Keys name what the credential is for.** A database user is `db/<database>/<USER>`, an app user is `app/<database>/<app>/<USER>`, and an API key is `apikey/<owner>/<NAME>`. The `road` prefix and the environment segment are gone, and the database is no longer put in the app slot. Labels read as "ROAD_DEPLOY on roadkitdb" or "ADMIN for road-kit on roadkitdb" (Sections 5.1, 5.2, 5.4, 5.5).
- **The kind `principal` is called `app`** (Section 5.1).
- **No production guard.** Live passwords are stored and changed like development ones, and any database's ADMIN may be stored. A password to keep from Claude is kept outside road-secrets (Sections 2, 3 item 2, 5.7). Exit 6 now means only that road-atlas cannot be read (Section 7.11).
- **`add` takes `--db`, `--app`, `--owner` and `--name`** by kind, in place of `--app` and `--env`. An app user's `--env` is still required, but is stored in metadata, not in the key. Its ORDS URL is derived from its database's `host` line (Sections 5.3, 7.3).
- **New command `rename`** moves an entry to a new key, keeping its password, and changes nothing outside the Keychain (Section 7.10a).
- **Version 1 entries keep working** for `list`, `get` and `copy` until renamed. Other commands refuse them and point to `rename` (Section 5.8).
- **ClipGrid shows labels** and no longer takes keys apart (Sections 7.2, 11).
- **The spec file is renamed** from `road-secrets-spec-v1.md` to `road-secrets-spec.md` (Section 4).
- The background on proxy connections now follows road-atlas `D-10` (Section 3, item 7). Open questions are replaced (Section 16).

## Changes in 1.10

- New command `generate`: prints one new password in the Section 6.1 format and does nothing else. No Keychain, database or road-atlas is involved (Section 7.8a).

## Changes in 1.9

- `road-secrets --version` (or `version`) prints one line to standard output: `road-secrets <semver> (<short commit>[-dirty], built <UTC date>)`, for example `road-secrets 1.9.0 (d5cb8ee, built 2026-11-28T23:20Z)`. The semver is kept in one constant and matches the spec's version. `tools/road-secrets/scripts/build-release.sh` bakes in the commit and build time, and the installer and `make road-secrets-release` use it. A plain `swift build` shows `(unknown commit, dev build)`.
- When `add` or `set` reads a value from standard input and standard input is a terminal, it now prints a prompt to standard error first: `Paste value for <key> (input hidden): ` for an API key, or `Current password for <key> (input hidden): ` when adopting a db user. Echo stays off, and a newline goes to standard error after Return. Piped input is unchanged and prints nothing (Sections 7.3, 7.5a).

## Changes in 1.8

- `copy` writes the `org.nspasteboard.ConcealedType` marker on the same pasteboard item as the value, for every kind, so clipboard managers treat it as concealed (Section 7.8).
- `list`'s output is now a stated interface, which ClipGrid depends on: three tab-separated fields per line, the same for every kind including `apikey` (Section 7.2).
- The `apikey` kind from 1.7 is built.

## Changes in 1.7

- A new kind, `apikey`, stores API keys for outside services, for example `road/shared/dev/apikey/OPENAI`. `app` may be `shared` for a key that no single app owns (Sections 1, 5.1).
- `add --kind apikey` imports the value from standard input, with no prompt and no echo. It removes one trailing newline only, and empty input exits 2. An optional `--note` is stored in metadata, never the value (Sections 5.3, 7.3, 7.5a).
- `set` on an `apikey` key replaces the value from standard input. Nothing is generated or rotated. `check` and `sync` print that there is nothing to do and exit 0 (Sections 7.5a, 7.6, 7.9).
- `list`, `get`, `copy` and `delete` work for `apikey` as for the other kinds.
- `apikey` keys may have `env` `prod` and may hold live keys. This is a deliberate exception chosen by Simon: Claude Code may read them unattended with no approval prompt. The production refusal still applies to `db` and `principal` keys (Sections 2, 3 item 11, 5.7).
- API key values are scrubbed from output like passwords (Section 8).
- The README must advise least-privilege, spend-capped keys (Section 11). Tests for `apikey` are listed in Section 13.

## Changes in 1.6

- `set`, `sync`, `get`, `copy`, `check` and `delete` take exactly one argument, the key as `list` prints it, and work from any folder. An existing key needs no other options (Section 7).
- A new `add` command creates an entry from named parts: `--app`, `--env`, `--kind` (required, never guessed) and `--name`, with the kind's first-time details. It applies every existing rule, does the first set, never asks a question and prints the key (Section 7.3).
- `add` refuses a key that already exists (exit 2) and points to `set`. `set`, `sync` and `check` on a missing key exit 3 and point to `add` (Sections 7.3 to 7.5).
- The first-time options `--connection`, `--wallet`, `--tns` and `--ords-url` move from `set` to `add`. `set` keeps `--via-admin` and `--yes` for db keys, and `--project` as an optional override for principal keys (Sections 7.4, 7.5).
- Adoption no longer prompts. `add` reads a db user's current password from standard input, with no prompt and no echo. Empty standard input exits 2 and suggests `--via-admin` (Section 7.3).
- The project folder for a principal key is the `--project` override, else the stored project, else `$ROAD_PROJECTS/<app>`, else `~/Projects/<app>`. It no longer comes from the current directory's git repository (Section 7.5).
- These two points record how the build already works. A self-change logs in directly as the user with `conn -cloudconfig`, not with `conn -name`, because a proxy connection would log in as its proxy schema (Section 7.4, step 7). A key with `env` `prod` is refused with exit 6 as soon as it is read (Section 5.1).

## Changes in 1.5

- Spikes S1 to S3 are done. Section 12 records the results and points to the journal.
- Items live in the login keychain. The dedicated keychain is removed from the layout, and `init` only checks access (Sections 4, 5.2, 7.1, 9.1). After a rebuild, expect one "Always Allow" prompt for each item read (Section 9.2).
- Exit 4 also covers `errSecAuthFailed` (-25293) from a refused read (Section 9.3).
- SQLcl runs with `set feedback on`, and `show user` is checked after every connect. `already exists` and `Connection failed` count as failures (Section 8).
- Connects and re-saves use `conn -cloudconfig <wallet zip>`, with `-replace`, instead of setting `TNS_ADMIN` to a wallet directory. The `wallet` metadata holds a zip or a directory (Sections 5.3, 7.3, 7.8, 8.1).
- User names are compared ignoring case during discovery (Section 7.3).
- Counts and timings are updated: 145 `LIVEHUB_DEPLOY` connections on quoratedb and 197 saved connections in all. A full re-save on quoratedb takes about 64 seconds, and discovery about 3 seconds (Sections 3.7, 8.1, 8.2).
- road-kit's `get-test-token.sh` exposing the password to `ps` is recorded as an open item for road-kit (Section 16).

## Changes in 1.4

- A `db` entry now covers every saved connection that logs in as its user, including proxy logins. `set`, `sync` and `check` discover them each time (Sections 3.7, 7.3, 7.5, 7.8).
- Production is checked per database, from road-atlas. ADMIN of a database that serves production is refused, which today rules out quoratedb (Sections 3.6, 3.8, 5.7).
- ADMIN keys use the database name as `app`, so each database has at most one (Section 5.5).
- Principal `set` and `sync` write `config/local.env`, and `check` compares it (Sections 3.9, 7.4, 7.11).
- Lowercase names are rejected, not converted. The approval rules now cover `copy` and full-path calls (Sections 5.1, 11).
- The ORDS URL is derived from road-atlas when not given. `set` warns that a principal's sessions will end (Section 7.4).
