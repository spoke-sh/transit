# Collaborative Document example

Two Zig editors share a note in a catalogued causal Document collection. Each
editor has its own signing key, replica identity and on-disk directory for
original requests and receipts. The SQL declaration opts into a four-revision
merge window. The installed server owns the collection and its partitions.
[Document operations](../../contracts/DOCUMENT_V1.md)

Run `just examples::document` in the development shell. The runner starts an
isolated installation, declares the collection through the console and grants
each editor access. It removes the installation after success and prints the
retained directory if a check fails. [Development tasks](../../tasks/README.md)

The editors prepare different titles and Unicode text against the same revision.
One publishes while the other is offline. The runner disconnects the second
editor after the authority accepts its request and restarts the server with the
same storage. After the operator restores the editor's revoked grant, it recovers
the original receipt. An independent reader pins that revision, pages through
both conflicting titles and reads the merged text `Aa🙂`.

The editors resolve the title and prepare another disconnected edit. An explicit
checkpoint closes the old merge epoch. The delayed proposal is fenced, the
editor reads its current replica progress and the earlier pin still identifies
the original accepted change. The reader releases its pin and the writer deletes
the note. Both can inspect the resulting tombstone with their current grants.

`example-station-document CONFIG.json` runs one bounded command. The
`prepare` command saves canonical change bytes locally. The `publish` and
`observe` commands use the saved operation identity. The `pin`, `field`,
`text`, `accepted_change` and `release` commands work with a retained read.
`head`, `resynchronize`, `checkpoint` and `delete` inspect or advance the
declared Document. [Editor configuration and commands](main.zig)

The Compose and Kubernetes/Substrate profiles run the same editing schedule
against a tiered installation with independent editor credentials. Reference
also replaces the physical editor worker before recovering its original
request. [Placement and recovery](docs/placement.md)
