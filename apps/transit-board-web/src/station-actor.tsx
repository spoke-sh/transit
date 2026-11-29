import { useState } from "react";
import { inspectActor, type ActorResponse } from "@transit/board-client/actor";
import { ReadStatus } from "./read-status";
import { useRead } from "./use-observation";

type Selection = {
  namespace: number;
  name: string;
  inboxOffset: string | null;
  outboxOffset: string | null;
  group: string | null;
};

export function StationActor({ pid }: { pid: string }) {
  const [namespace, setNamespace] = useState("1");
  const [name, setName] = useState("");
  const [inboxOffset, setInbox] = useState("");
  const [outboxOffset, setOutbox] = useState("");
  const [group, setGroup] = useState("");
  const [control, setControl] = useState<Selection | null>(null);
  return (
    <section aria-label="Station actor">
      <form
        onSubmit={(event) => {
          event.preventDefault();
          const requested = Number(namespace);
          if (Number.isSafeInteger(requested) && requested > 0 && name.trim())
            setControl({
              namespace: requested,
              name: name.trim(),
              inboxOffset: inboxOffset || null,
              outboxOffset: outboxOffset || null,
              group: group || null,
            });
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
        {(
          [
            ["Inbox offset", inboxOffset, setInbox],
            ["Outbox offset", outboxOffset, setOutbox],
            ["Journal group", group, setGroup],
          ] as const
        ).map(([label, value, update]) => (
          <label key={label}>
            {label}{" "}
            <input
              inputMode="numeric"
              maxLength={20}
              pattern={label === "Journal group" ? "[1-9][0-9]*" : "0|[1-9][0-9]*"}
              value={value}
              onChange={(event) => {
                update(event.target.value);
                setControl(null);
              }}
            />
          </label>
        ))}
        <button type="submit">Inspect actor</button>
      </form>
      {control && <ActorProgress pid={pid} control={control} />}
    </section>
  );
}

function ActorProgress({ pid, control }: { pid: string; control: Selection }) {
  const view = useRead(JSON.stringify(["actor", pid, control]), (signal) =>
    inspectActor(
      {
        pid,
        control: { named: { namespace: control.namespace, name: control.name } },
        expected: null,
        inbox_offset: control.inboxOffset,
        outbox_offset: control.outboxOffset,
        journal_group: control.group,
      },
      signal,
    ),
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
            const cut = label === "journal" ? actor.journal : actor[label].cut;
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
      <table>
        <caption>Queue scheduling</caption>
        <thead>
          <tr>
            <th>Queue</th>
            <th>Scheduled</th>
            <th>Active leases</th>
            <th>Blocked</th>
            <th>Terminal</th>
          </tr>
        </thead>
        <tbody>
          {(["inbox", "outbox"] as const).map((name) => {
            const queue = actor[name];
            return (
              <tr key={name}>
                <th>{name}</th>
                <td>{queue.scheduled}</td>
                <td>{queue.active}</td>
                <td>{queue.blocked}</td>
                <td>{queue.terminal}</td>
              </tr>
            );
          })}
        </tbody>
      </table>
      {(["inbox", "outbox"] as const).map((name) => {
        const item = actor[name].item;
        if (!item) return null;
        return (
          <section key={name}>
            <h3>
              {name} offset {item.offset}
            </h3>
            <dl>
              <dt>Disposition</dt>
              <dd>{item.state}</dd>
              <dt>Acquisition attempts</dt>
              <dd>{item.attempts}</dd>
              <dt>Lease epoch</dt>
              <dd>{item.lease_epoch}</dd>
              <dt>Recorded lease deadline (ms)</dt>
              <dd>{item.expires_ms ?? "None"}</dd>
              <dt>Blocked reason</dt>
              <dd>
                {"dead_letter" in item.blocked
                  ? "Dead letter to object " + item.blocked.dead_letter.object.object
                  : "exhausted" in item.blocked
                    ? "Attempts exhausted"
                    : "None"}
              </dd>
            </dl>
          </section>
        );
      })}
      {control.group && (
        <section>
          <h3>Journal group {control.group}</h3>
          {actor.journal_group ? (
            <dl>
              <dt>Generation</dt>
              <dd>{actor.journal_group.group.generation}</dd>
              <dt>Committed next offset</dt>
              <dd>{actor.journal_group.next}</dd>
              <dt>Offset lag</dt>
              <dd>{(BigInt(actor.journal.next) - BigInt(actor.journal_group.next)).toString()}</dd>
            </dl>
          ) : (
            <p>No group progress recorded.</p>
          )}
        </section>
      )}
      <button onClick={view.retry}>Refresh actor</button>
    </article>
  );
}
