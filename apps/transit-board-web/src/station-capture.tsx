import { useState } from "react";
import { inspectCapture } from "@transit/board-client/actor";
import { ReadStatus } from "./read-status";
import { useRead } from "./use-observation";

type Selection = { name: string; namespace: number; id: string };

export function StationCapture({ pid }: { pid: string }) {
  const [selection, setSelection] = useState<Selection | null>(null);
  return (
    <section aria-label="Exchange capture">
      <h2>Exchange capture</h2>
      <form
        onChange={() => setSelection(null)}
        onSubmit={(event) => {
          event.preventDefault();
          const fields = new FormData(event.currentTarget);
          const namespace = Number(fields.get("namespace"));
          const id = String(fields.get("capture"));
          const name = String(fields.get("state")).trim();
          if (
            name &&
            Number.isSafeInteger(namespace) &&
            namespace > 0 &&
            /^[1-9][0-9]{0,19}$/.test(id)
          )
            setSelection({ name, namespace, id });
        }}
      >
        <label>
          Capture namespace{" "}
          <input required name="namespace" type="number" min="1" step="1" defaultValue="1" />
        </label>
        <label>
          Capture state KV <input required name="state" maxLength={255} />
        </label>
        <label>
          Capture ID{" "}
          <input required name="capture" inputMode="numeric" pattern="[1-9][0-9]*" maxLength={20} />
        </label>
        <button type="submit">Inspect capture</button>
      </form>
      {selection && <CaptureOutcome pid={pid} selection={selection} />}
    </section>
  );
}

function CaptureOutcome({ pid, selection }: { pid: string; selection: Selection }) {
  const view = useRead(JSON.stringify(["capture", pid, selection]), (signal) =>
    inspectCapture(
      {
        pid,
        state: { named: { name: selection.name, namespace: selection.namespace } },
        capture_id: selection.id,
        expected: null,
      },
      signal,
    ),
  );
  if (!view.value)
    return <ReadStatus failure={view.failure} subject="Exchange capture" retry={view.retry} />;
  const capture = view.value.observation;
  return (
    <dl>
      <dt>Capture phase</dt>
      <dd>{capture.phase}</dd>
      <dt>Disposition</dt>
      <dd>{capture.disposition ?? "Open"}</dd>
      <dt>Coverage</dt>
      <dd>
        {capture.coverage.members} members · {capture.coverage.bytes} bytes
      </dd>
      {capture.preparation ? (
        <>
          <dt>Preparation failure</dt>
          <dd>
            {capture.preparation.field}
            {capture.preparation.field_truncated && "…"} · {capture.preparation.cause}
            {capture.preparation.cause_truncated && "…"}
          </dd>
        </>
      ) : (
        <>
          <dt>Terminal status</dt>
          <dd>{view.value.protocol_status ?? (capture.terminal ? "Unspecified" : "Pending")}</dd>
        </>
      )}
      <dt>Caller hold</dt>
      <dd>{capture.caller_held ? "Held" : "Released"}</dd>
      {capture.failure && (
        <>
          <dt>Capture failure</dt>
          <dd>
            {capture.failure.reason} · {capture.failure.operation} ·{" "}
            {capture.failure.prefix.members} retained members
          </dd>
        </>
      )}
      {capture.native && (
        <>
          <dt>Native effect</dt>
          <dd>
            {capture.native.id} · {capture.native.phase}
          </dd>
          <dt>Attempt</dt>
          <dd>{capture.native.attempt ?? "Pending"}</dd>
          <dt>Native position</dt>
          <dd>{capture.native.position}</dd>
          <dt>Committed Queue source</dt>
          <dd>
            <code>{capture.native.source}</code>
          </dd>
        </>
      )}
      <dt>Declaration</dt>
      <dd>
        <code>{capture.declaration}</code>
      </dd>
      <dt>Policy revision</dt>
      <dd>{capture.policy_revision}</dd>
    </dl>
  );
}
