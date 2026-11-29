import { useState } from "react";
import { inspectActor, type ActorResponse } from "@transit/board-client/actor";
import { ReadStatus } from "./read-status";
import { useRead } from "./use-observation";

export function StationActor({ pid }: { pid: string }) {
  const [namespace, setNamespace] = useState("1");
  const [name, setName] = useState("");
  const [control, setControl] = useState<{ namespace: number; name: string } | null>(null);
  return (
    <section aria-label="Station actor">
      <form
        onSubmit={(event) => {
          event.preventDefault();
          const requested = Number(namespace);
          if (Number.isSafeInteger(requested) && requested > 0 && name.trim())
            setControl({ namespace: requested, name: name.trim() });
        }}
      >
        <label>
          Control KV namespace{" "}
          <input
            required
            type="number"
            min="1"
            step="1"
            value={namespace}
            onChange={(event) => {
              setNamespace(event.target.value);
              setControl(null);
            }}
          />
        </label>
        <label>
          Control KV name{" "}
          <input
            required
            maxLength={128}
            value={name}
            onChange={(event) => {
              setName(event.target.value);
              setControl(null);
            }}
          />
        </label>
        <button type="submit">Inspect actor</button>
      </form>
      {control && <ActorProgress pid={pid} control={control} />}
    </section>
  );
}

function ActorProgress({
  pid,
  control,
}: {
  pid: string;
  control: { namespace: number; name: string };
}) {
  const view = useRead(JSON.stringify(["actor", pid, control]), (signal) =>
    inspectActor({ pid, control: { named: control }, expected: null }, signal),
  );
  if (!view.value)
    return <ReadStatus failure={view.failure} subject="Station actor" retry={view.retry} />;
  const actor = view.value,
    progress = actor.progress;
  const objects: [string, ActorResponse["control"]][] = [
    ["Control KV", actor.control],
    ["State KV", actor.state],
    ["Table", actor.table],
  ];
  if (actor.document) objects.push(["Document", actor.document.interpretation]);
  return (
    <article>
      <h2>Station actor {actor.pid}</h2>
      <dl>
        <dt>Actor definition</dt>
        <dd>
          <code>{actor.actor}</code>
        </dd>
        <dt>Behavior</dt>
        <dd>
          <code>{actor.behavior}</code> · code {actor.code}
        </dd>
        <dt>State</dt>
        <dd>
          {progress.retired
            ? "Retired"
            : progress.blocked
              ? "Blocked"
              : progress.initialized
                ? "Initialized"
                : "Initializing"}
        </dd>
        <dt>Activation</dt>
        <dd>
          {actor.activation.lifecycle} · generation {actor.activation.generation} · native position{" "}
          {actor.activation.position}
        </dd>
        <dt>Turn progress</dt>
        <dd>
          {progress.completed} completed · next turn {progress.next_turn}
        </dd>
        <dt>Pending phase</dt>
        <dd>{progress.phase ?? "None"}</dd>
        <dt>Conflict retries</dt>
        <dd>{progress.retries}</dd>
        <dt>Held claim turn</dt>
        <dd>
          {progress.claim_turn ?? "None"}
          {progress.pending_release && " · release pending"}
        </dd>
        <dt>Policy revision</dt>
        <dd>{actor.policy_revision}</dd>
      </dl>
      <table>
        <caption>Declared data objects</caption>
        <thead>
          <tr>
            <th>Role</th>
            <th>Object</th>
            <th>Definition revision</th>
          </tr>
        </thead>
        <tbody>
          {objects.map(([label, definition]) => (
            <tr key={label}>
              <th>{label}</th>
              <td>{definition.object.object}</td>
              <td>{definition.revision}</td>
            </tr>
          ))}
        </tbody>
      </table>
      <table>
        <caption>Observed log positions</caption>
        <thead>
          <tr>
            <th>Log</th>
            <th>Object</th>
            <th>Partition</th>
            <th>Retained from</th>
            <th>Next offset</th>
            <th>Next LSN</th>
          </tr>
        </thead>
        <tbody>
          {(["inbox", "journal", "outbox"] as const).map((label) => {
            const cut = actor[label];
            return (
              <tr key={label}>
                <th>{label}</th>
                <td>{cut.target.interpretation.object.object}</td>
                <td>{cut.target.partition}</td>
                <td>{cut.retained_from}</td>
                <td>{cut.next}</td>
                <td>{cut.accepted.next_lsn}</td>
              </tr>
            );
          })}
        </tbody>
      </table>
      <button onClick={view.retry}>Refresh actor</button>
    </article>
  );
}
