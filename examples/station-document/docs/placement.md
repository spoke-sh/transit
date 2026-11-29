# Document placement and recovery

Run `just examples::document-compose` or `just examples::document-reference`
in the pinned development shell. Reference uses the owned infrastructure and
runtime image described by the [reference launcher guide](../../../launchers/README.md).
Both profiles create an isolated installation and remove the resources they own.

Two editors submit signed changes directly to a catalogued causal Document
collection. Each editor has a distinct principal, replica ID and directory
for its original requests. The server owns the durable Document partitions.
Only the server receives the credentials and private CA for the fixture's
pinned MinIO service. The placement probe checks that the authority is
reachable and that the private object store and an external TCP address are
inaccessible from the editor network.

Compose runs each editor command in its own container, with a read-only root
filesystem and mounts for that editor's signing key and originals. Reference
uses two independent Substrate Actors under gVisor. Each activation registers
an ephemeral public key under a fresh challenge. The operator checks the
Actor and template identity and rotates the credential from its exact previous
epoch. The editor keeps original operations on its Actor volume across
activations. The reference schedule also removes the physical worker hosting
one editor after a lost reply.

The schedule freezes two edits to the same title and text revision, then drops
one reply after the authority has accepted its change. After server replacement,
the editor observes the original receipt under its restored grant. A retained
reader verifies both title alternatives and the merged Unicode text. The
editors resolve the title, checkpoint the merge window, inspect a fenced
offline edit and resynchronize. Releasing the read closes its historical
view. Deletion leaves an inspectable tombstone and the editor can still recover
its earlier receipt. [Editor commands](../README.md)
