import { useState } from "react";
import { DataCatalog } from "@transit/board-client/catalog";
import { useMetadata, Unavailable } from "./data-metadata";

const catalog = new DataCatalog();
type Selector = Parameters<DataCatalog["documentHead"]>[0];

export function DocumentMetadata({
  interpretation,
  partitions,
}: {
  interpretation: Selector["interpretation"];
  partitions: number;
}) {
  const [document, setDocument] = useState("");
  const [partition, setPartition] = useState("0");
  const [selection, setSelection] = useState<Selector>();
  const state = useMetadata(
    JSON.stringify(["document head", selection]),
    (signal) => catalog.documentHead(selection!, signal),
    selection !== undefined,
  );
  const result = state.value;
  const head = result && "observed" in result ? result.observed.head : null;
  const cut = head && ("live" in head ? head.live.cut : head.deleted.previous);
  return (
    <details
      onToggle={(event) => {
        if (!event.currentTarget.open) setSelection(undefined);
      }}
    >
      <summary>Inspect a Document head</summary>
      <form
        onSubmit={(event) => {
          event.preventDefault();
          setSelection({ interpretation, document, partition: Number(partition) });
        }}
      >
        <label>
          Document ID
          <input
            value={document}
            required
            pattern="[0-9a-f]{32}"
            maxLength={32}
            placeholder="32 lowercase hex digits"
            onChange={(event) => {
              setDocument(event.currentTarget.value);
              setSelection(undefined);
            }}
          />
        </label>
        <label>
          Partition
          <input
            type="number"
            step="1"
            min={0}
            max={partitions - 1}
            required
            value={partition}
            onChange={(event) => {
              setPartition(event.currentTarget.value);
              setSelection(undefined);
            }}
          />
        </label>
        <button disabled={!/^[0-9a-f]{32}$/.test(document) || /^0+$/.test(document)}>
          Inspect head
        </button>
      </form>
      {selection && (
        <section aria-label="Document head">
          {!result ? (
            <Unavailable error={state.error} retry={state.retry} />
          ) : "recovering" in result ? (
            <p>Recovering through log position {result.recovering.position.next_lsn}.</p>
          ) : !head || !cut ? (
            <p>No Document head observed.</p>
          ) : (
            <dl>
              <dt>Status</dt>
              <dd>{"live" in head ? "Live" : "Deleted"}</dd>
              <dt>Revision</dt>
              <dd>{"live" in head ? cut.accepted_revision : head.deleted.deleted_revision}</dd>
              <dt>Merge epoch</dt>
              <dd>{cut.merge_epoch}</dd>
              <dt>Earliest retained revision</dt>
              <dd>{cut.retained_from}</dd>
              <dt>Definition revision at acceptance</dt>
              <dd>{cut.target.partition.interpretation.revision}</dd>
              <dt>Accepted log position</dt>
              <dd>{"live" in head ? cut.accepted.next_lsn : head.deleted.accepted.next_lsn}</dd>
              {"live" in head && (
                <>
                  <dt>Unresolved conflicts</dt>
                  <dd>{head.live.unresolved_conflicts}</dd>
                </>
              )}
            </dl>
          )}
        </section>
      )}
    </details>
  );
}
