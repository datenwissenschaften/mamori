# Secrets

Every secret lives in one vault, such as a self-hosted Vaultwarden. Server configuration is only a sync target. A secret never appears in chat, in an agent's transcript, in shell history, in a log, or in a repository.

## Let an agent use the vault

The admin unlocks the Bitwarden CLI and hands the agent a session file, not the master password:

```sh
(umask 077 && bw unlock --raw >~/.bw-session)
```

The agent reads the session from the file for each command and pipes values straight to where they belong:

```sh
BW_SESSION="$(<~/.bw-session)" bw get password <item> | ssh <alias> "sudo sh -c 'umask 077 && cat >/path/to/secret'"
```

When the work is done, lock the vault and delete the file:

```sh
BW_SESSION="$(<~/.bw-session)" bw lock
rm ~/.bw-session
```

## Rules

- Move secrets through pipes, from vault to server or server to server. Never print them, and never pass them as command-line arguments, which other users can read in the process list.
- An agent asks the admin to unlock the vault. It never asks for the master password or a secret in chat.
- Run `gitleaks dir . --redact` before every push.
