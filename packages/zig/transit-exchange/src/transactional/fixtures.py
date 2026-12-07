#!/usr/bin/env python3
"""Independent offline Exchange vectors: Python JSON/hashlib, explicit verdicts.

No Transit binary is invoked. --write replaces the checked-in corpus; the default
checks it. Hash domains and field order are specified in STATION_EXCHANGE_V1.
"""
import argparse
import copy
import hashlib
import json
from pathlib import Path
import re

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[4]
DEFINITION = re.search(r"pub const Definition = enum \{\s*([a-f0-9]{64}),",
                       (ROOT / "packages/zig/transit-protocol/src/Growth.zig").read_text())[1]


def canonical(value):
    return json.dumps(value, ensure_ascii=True, separators=(",", ":"))


def digest(value):
    return list(hashlib.sha256(value).digest())


def hashed(domain, value):
    return digest(domain.encode() + canonical(value).encode())


def content(value):
    return dict(bytes=len(value), sha256=digest(value))


def vectors():
    scope = dict(realm=1, resource=2, catalog=2**63 + 9)

    def operation(number):
        return dict(scope=scope, principal=7, operation=number)

    def definition(number):
        return dict(object=dict(scope=scope, branch=1, object=2**63 + number),
                    revision=1, digest=digest(str(number).encode()))

    def partition(number):
        return dict(definition=DEFINITION, interpretation=definition(number), partition=0)

    capture = operation(2**63 + 11)
    original = dict(capture=capture, caller=9,
                    input=dict(target=partition(6), operation=operation(50), ordinal=0), protocol=1,
                    metadata=definition(1), stream=partition(2), outbox=partition(3),
                    destination=definition(4), policy=definition(5), deadline_ms=10000,
                    parent=None, limits=dict(chunk_bytes=65536, bytes=1048576, chunks=100000, followups=1))
    original_hash = hashed("transit.exchange.transactional.original.v1", original)

    def cut(next_offset):
        return dict(target=partition(2), accepted=dict(partition=99, next_lsn=next_offset + 1),
                    retained_from=0, next=next_offset)

    def initial(direction):
        return dict(chunks=0, bytes=0, chain=hashed("transit.exchange.transactional.start.v1",
                    dict(original=original_hash, direction=direction)), last=None)

    def chunk(direction, ordinal, offset, raw, log_offset):
        return dict(capture=capture, direction=direction, ordinal=ordinal, kind=1,
                    offset=offset, length=len(raw), digest=digest(raw),
                    record=dict(target=partition(2), operation=operation(100 + log_offset), ordinal=0),
                    log_offset=log_offset, cut=cut(log_offset + 1))

    def advance(previous, member):
        return dict(chunks=previous["chunks"] + 1, bytes=previous["bytes"] + member["length"],
                    chain=hashed("transit.exchange.transactional.chunk.v1", dict(previous=previous["chain"], chunk=member)),
                    last=dict(offset=member["log_offset"], accepted=member["cut"]["accepted"]))

    request = chunk("request", 0, 0, b"", 0)
    response1 = chunk("response", 0, 0, b"abc\x00", 1)
    response2 = chunk("response", 1, 4, b"\xffxyz", 2)
    request_seal = dict(capture=capture, direction="request", coverage=advance(initial("request"), request),
                        witness=content(b"frozen-request"))
    response_seal = dict(capture=capture, direction="response",
                         coverage=advance(advance(initial("response"), response1), response2),
                         witness=content(b"adapter-terminal"))
    source = dict(record=dict(target=partition(3), operation=operation(200), ordinal=0), offset=0,
                  execution=dict(realm=1, pid=9, principal=7, generation=1, code=1, workload=None,
                                 transaction=operation(201)), row_sha256=digest(b"committed-outbox-row"))
    commitment = dict(key=hashed("transit.effect.row.v1", dict(object=source["record"]["target"]["interpretation"]["object"],
                                                            partition=0, operation=operation(200), ordinal=0)),
                      digest=hashed("transit.effect.binding.v1", source))
    pending = dict(capture=capture, request=request_seal, source=source, commitment=commitment,
                   saved=content(b"exact-signed-original-admission"))
    admitted = dict(pending=hashed("transit.exchange.transactional.pending.v1", pending), effect=10,
                    receipt=content(b"original-admission-receipt"))
    attempt = dict(effect=10, attempt=11, executor=12, generation=1, receipt=content(b"native-attempt-receipt"))
    observed = dict(effect=10, attempt=attempt, disposition="observed", receipt=content(b"native-observation"), seal=response_seal)
    closed = dict(effect=10, attempt=attempt, disposition="closed_unknown", receipt=content(b"native-closure"), seal=None)
    cancelled = dict(effect=10, attempt=None, disposition="cancelled", receipt=content(b"native-cancelled"), seal=None)
    hold_pending = dict(capture=capture, token=operation(300), holder=9, purpose="caller", cut=cut(1),
                        acquire=operation(301), release=None, phase="pending", acquired=None, released=None)
    hold_held = dict(hold_pending, phase="held", acquired=content(b"hold-acquired"))
    hold_releasing = dict(hold_held, release=operation(302), phase="releasing")
    hold_released = dict(hold_releasing, phase="released", released=content(b"hold-released"))
    consumer_pending = dict(capture=capture, token=operation(310), holder=14, purpose="consumer", cut=cut(3),
                            acquire=operation(311), release=None, phase="pending", acquired=None, released=None)
    consumer_held = dict(consumer_pending, phase="held", acquired=content(b"consumer-acquired"))
    consumer_releasing = dict(consumer_held, release=operation(312), phase="releasing")
    consumer_released = dict(consumer_releasing, phase="released", released=content(b"consumer-released"))
    descendant_pending = dict(capture=capture, token=operation(320), holder=9, purpose="descendant", cut=cut(3),
                              acquire=operation(321), release=None, phase="pending", acquired=None, released=None)
    descendant_held = dict(descendant_pending, phase="held", acquired=content(b"descendant-acquired"))
    descendant_releasing = dict(descendant_held, release=operation(322), phase="releasing")
    descendant_released = dict(descendant_releasing, phase="released", released=content(b"descendant-released"))
    lineage = dict(root=capture, parent=capture, child=operation(2**63 + 12), hold=operation(320),
                   ordinal=1, reason="retry", policy=definition(5), context=content(b"followup-route-context"))

    def record(kind, value):
        return canonical(dict(definition=DEFINITION, body={kind: value}))

    def scenario(name, late=False, recover=False, preparation=False, cancel=False):
        steps = []
        revision = 0

        def add(kind, value, raw=b"", accepted=True):
            nonlocal revision
            encoded = record("step", dict(expected_revision=revision, event={kind: value}))
            if accepted:
                revision += 1
            steps.append(dict(encoded=encoded, raw=raw.hex(), accepted=accepted, revision=revision))

        def duplicate():
            steps.append(dict(steps[-1]))

        def hold(before, after, accepted=True):
            add("hold", dict(before=before, after=after), accepted=accepted)

        add("acknowledge", {}, accepted=False)
        add("chunk", request)
        add("seal", request_seal, accepted=False)  # dependency absent
        hold(None, hold_pending)
        hold(hold_pending, hold_held)
        duplicate()
        if preparation:
            add("close_capture", content(b"preparation-failure"))
            add("close_capture", content(b"changed-cause"), accepted=False)
            add("complete", {})
            add("pending", pending, accepted=False)
        else:
            add("seal", request_seal)
            add("pending", pending)
            duplicate()
            add("admitted", admitted)
            add("acknowledge", {})
            duplicate()
            add("chunk", response1, b"abc\x00", accepted=False)  # no attempt
            if cancel:
                add("outcome", cancelled)
                add("close_capture", content(b"unattempted-cancel"))
                add("chunk", response1, b"abc\x00", accepted=False)
            elif recover:
                add("outcome", closed)  # original attempt recovered from closure
                add("close_capture", content(b"worker-lost"))
                add("chunk", response1, b"abc\x00", accepted=False)
            else:
                add("attempt", attempt)
                if late:
                    add("outcome", closed)
                add("chunk", response1, b"abc\x00")
                duplicate()
                add("chunk", response2, b"\xffxyz")
                add("seal", response_seal)
                add("outcome", observed, accepted=not late)
            hold(hold_held, hold_releasing, accepted=False)  # caller not completed
            add("complete", {})
            add("attempt", attempt, accepted=False)  # settled authorization never reopens
            add("followup", {})
            add("followup", {}, accepted=False)
        if not preparation:
            hold(None, consumer_pending)
            hold(consumer_pending, consumer_held)
            hold(None, descendant_pending)
            hold(descendant_pending, descendant_held)
        add("retire", {}, accepted=False)
        hold(hold_held, hold_releasing)
        add("retire", {}, accepted=False)  # uncertain release still holds
        hold(hold_releasing, hold_released)
        duplicate()
        hold(hold_released, hold_pending, accepted=False)
        if not preparation:
            add("retire", {}, accepted=False)  # consumer and descendant still hold
            hold(consumer_held, consumer_releasing)
            hold(consumer_releasing, consumer_released)
            add("retire", {}, accepted=False)  # descendant still holds
            hold(descendant_held, descendant_releasing)
            add("retire", {}, accepted=False)  # uncertain descendant release still holds
            hold(descendant_releasing, descendant_released)
        add("retire", {})
        duplicate()
        add("followup", {}, accepted=False)
        disposition = None if preparation else ("cancelled" if cancel else ("closed_unknown" if late or recover else "observed"))
        return dict(name=name, steps=steps, disposition=disposition)

    records = [("original", original), ("chunk", request), ("chunk", response1), ("chunk", response2),
               ("seal", request_seal), ("seal", response_seal), ("pending", pending), ("hold", hold_held)]
    prepared = dict(capture=capture, append=request["record"]["operation"], direction="request",
                    ordinal=0, kind=1, offset=0, length=0, digest=digest(b""), attempt=None)
    head = dict(definition=DEFINITION, original=original, revision=0,
                request=initial("request"), response=initial("response"),
                request_seal=None, response_seal=None, prepared=None, attempt=None)
    preparing = copy.deepcopy(head)
    preparing.update(revision=1, prepared=prepared)
    finalized = copy.deepcopy(head)
    finalized.update(revision=2, request=request_seal["coverage"])
    sealed = copy.deepcopy(finalized)
    sealed.update(revision=3, request_seal=request_seal)
    records += [("preparation", prepared), ("head", head), ("head", preparing),
                ("head", finalized), ("head", sealed), ("lineage", lineage),
                ("hold", consumer_held), ("hold", descendant_held)]
    invalid = []
    envelope = json.loads(record("original", original))
    foreign = copy.deepcopy(envelope)
    foreign["definition"] = "0" * 64
    invalid.append(canonical(foreign))
    invalid.append(canonical(dict(body=envelope["body"])))
    invalid.append(record("original", original) + " ")
    invalid.append(record("original", original)[:-1])
    invalid.append('{"definition":"' + DEFINITION + '",' + record("original", original)[1:])
    storage_keys = [dict(kind=kind, direction=direction, ordinal=ordinal,
                        key=hashed("transit.exchange.storage.key.v1", dict(capture=capture, kind=kind,
                                   direction=direction, ordinal=ordinal)))
                    for kind, direction, ordinal in (("head", "request", 0), ("member", "request", 0),
                        ("member", "response", 0), ("member", "request", 2**63 + 1), ("witness", "request", 0),
                        ("state", "request", 0), ("pending", "request", 0), ("failure", "request", 0),
                        ("lineage", "request", 1), ("staging", "request", 100))]
    hold_key = hashed("transit.exchange.storage.hold.v1", dict(capture=capture, token=operation(300)))
    return dict(original=original, original_hash=original_hash, storage_keys=storage_keys,
                hold_key=hold_key,
                storage_token=hashed("transit.exchange.storage.token.v1", capture)[:16],
                records=[dict(encoded=record(kind, value), sha256=digest(record(kind, value).encode())) for kind, value in records],
                invalid=invalid, scenarios=[scenario("observed"), scenario("late-seal", late=True),
                                           scenario("lost-attempt-binding", recover=True), scenario("preparation", preparation=True),
                                           scenario("cancelled-and-holds", cancel=True)])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write", action="store_true")
    args = parser.parse_args()
    expected = json.dumps(vectors(), indent=2) + "\n"
    path = HERE / "fixtures.json"
    if args.write:
        path.write_text(expected)
    elif path.read_text() != expected:
        raise SystemExit("transactional Exchange fixture drift; run fixtures.py --write")
    print("Transactional Exchange: independent canonical/hash and five explicit trace fixtures passed")


if __name__ == "__main__":
    main()
