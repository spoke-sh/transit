import { readDefinition } from "@transit/query-client/definition";
import { QueryError } from "@transit/query-client/error";
import { boundedQueryJson } from "@transit/query-client/logical";
import {
  ActorRequest as validRequest,
  ActorResponse as validResponse,
  CaptureRequest as validCaptureRequest,
  CaptureResponse as validCaptureResponse,
} from "./actor-validators.js";
import { request } from "./request";
import type { ActorRequest, ActorResponse, CaptureRequest, CaptureResponse } from "./types";

export type { ActorResponse } from "./types";
export async function inspectActor(
  selection: Omit<ActorRequest, "definition">,
  signal?: AbortSignal,
) {
  const body = { ...selection, definition: readDefinition };
  if (!boundedQueryJson(body, 4096) || !validRequest(body) || !/^[1-9][0-9]{0,19}$/.test(body.pid))
    throw new QueryError(0, "InvalidActorRequest");
  const value = await request(
    "/api/v1/station/actor",
    (v: unknown): v is ActorResponse => boundedQueryJson(v, 262144) && validResponse(v),
    { body, signal },
  );
  if (
    value.pid !== body.pid ||
    (body.expected != null && value.actor !== body.expected) ||
    (value.inbox.item?.offset ?? null) !== (body.inbox_offset ?? null) ||
    (value.outbox.item?.offset ?? null) !== (body.outbox_offset ?? null) ||
    (value.journal_group != null &&
      (value.journal_group.group.id !== body.journal_group ||
        BigInt(value.journal_group.next) > BigInt(value.journal.next))) ||
    ![value.inbox.cut, value.outbox.cut, value.journal].every(
      (cut) =>
        cut.target.definition === readDefinition &&
        /^(0|[1-9][0-9]{0,19})$/.test(cut.retained_from) &&
        /^(0|[1-9][0-9]{0,19})$/.test(cut.next) &&
        BigInt(cut.retained_from) <= BigInt(cut.next),
    )
  )
    throw new QueryError(0, "ResultIdentityChanged");
  if ("exact" in selection.control) {
    const expected = selection.control.exact,
      actual = value.control;
    if (
      expected.revision !== actual.revision ||
      expected.digest !== actual.digest ||
      expected.object.branch !== actual.object.branch ||
      expected.object.object !== actual.object.object ||
      expected.object.scope.realm !== actual.object.scope.realm ||
      expected.object.scope.resource !== actual.object.scope.resource ||
      expected.object.scope.catalog !== actual.object.scope.catalog
    )
      throw new QueryError(0, "ResultIdentityChanged");
  }
  return value;
}

export async function inspectCapture(
  selection: Omit<CaptureRequest, "definition">,
  signal?: AbortSignal,
) {
  const { pid } = selection;
  const body = { ...selection, definition: readDefinition };
  if (
    !boundedQueryJson(body, 4096) ||
    !validCaptureRequest(body) ||
    !/^[1-9][0-9]{0,19}$/.test(pid)
  )
    throw new QueryError(0, "InvalidCaptureRequest");
  const value = await request(
    "/api/v1/station/capture",
    (v: unknown): v is CaptureResponse => boundedQueryJson(v, 262144) && validCaptureResponse(v),
    { body, signal },
  );
  const { observation } = value;
  if (
    (selection.expected != null && observation.declaration !== selection.expected) ||
    observation.capture_id !== selection.capture_id ||
    observation.pid !== pid ||
    (observation.disposition === "observed" &&
      (observation.native?.phase !== "observed" || !observation.terminal))
  )
    throw new QueryError(0, "ResultIdentityChanged");
  return value;
}
