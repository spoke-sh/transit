import type { CatalogRequest, CatalogResponse } from "./types";
import {
  CatalogRequest as validRequest,
  CatalogResponse as validResponse,
} from "./catalog-validators.js";
import { readDefinition } from "@transit/query-client/definition";
import { QueryError } from "@transit/query-client/error";
import { boundedQueryJson } from "@transit/query-client/logical";
import { request } from "./request";
export type { CatalogRequest } from "./types";
type Catalog = Extract<CatalogResponse, { catalog: unknown }>["catalog"];
export type CatalogDescription = Extract<Catalog, { description: unknown }>["description"];
export type CatalogTables = Extract<Catalog, { tables: unknown }>["tables"];
export type CatalogNamespaces = Extract<Catalog, { namespaces: unknown }>["namespaces"];
export type CatalogTable = Extract<CatalogResponse, { table: unknown }>["table"];
export type CatalogStorage = Extract<CatalogResponse, { storage: unknown }>["storage"];
export type CatalogEntry = NonNullable<CatalogTables["entries"][number]>;
export type CatalogDependencies = Extract<
  CatalogResponse,
  { dependencies: unknown }
>["dependencies"];

type DocumentSelector = Extract<
  CatalogRequest["action"],
  { document_head: unknown }
>["document_head"];
type DocumentObservation = Extract<CatalogResponse, { document_head: unknown }>["document_head"];
function counter(text: string) {
  return /^[1-9][0-9]{0,19}$/.test(text) && BigInt(text) <= 0xffffffffffffffffn;
}
function sameObject(
  a: DocumentSelector["interpretation"]["object"],
  b: DocumentSelector["interpretation"]["object"],
) {
  return (
    a.object === b.object &&
    a.branch === b.branch &&
    a.scope.realm === b.scope.realm &&
    a.scope.resource === b.scope.resource &&
    a.scope.catalog === b.scope.catalog
  );
}
export function matchesDocumentObservation(
  selection: DocumentSelector,
  result: DocumentObservation,
) {
  if ("recovering" in result) {
    const progress = result.recovering;
    return (
      !progress.complete &&
      progress.examined <= 64 &&
      counter(progress.position.partition) &&
      counter(progress.position.next_lsn)
    );
  }
  const { target, policy_revision, head } = result.observed;
  const expected = selection.interpretation;
  if (
    !counter(policy_revision) ||
    target.document !== selection.document ||
    target.partition !== selection.partition ||
    target.interpretation.revision !== expected.revision ||
    target.interpretation.digest !== expected.digest ||
    !sameObject(target.interpretation.object, expected.object)
  )
    return false;
  if (head === null) return true;
  const cut = "live" in head ? head.live.cut : head.deleted.previous;
  const basis = cut.target.partition.interpretation;
  if (
    cut.target.partition.definition !== readDefinition ||
    cut.target.document !== target.document ||
    cut.target.partition.partition !== target.partition ||
    !sameObject(basis.object, expected.object) ||
    !counter(basis.revision) ||
    !counter(expected.revision) ||
    BigInt(basis.revision) > BigInt(expected.revision) ||
    (basis.revision === expected.revision && basis.digest !== expected.digest) ||
    !counter(cut.merge_epoch) ||
    !counter(cut.retained_from) ||
    !counter(cut.accepted_revision) ||
    BigInt(cut.retained_from) > BigInt(cut.accepted_revision) ||
    !counter(cut.accepted.partition) ||
    !counter(cut.accepted.next_lsn)
  )
    return false;
  if ("live" in head) return true;
  const deleted = head.deleted;
  return (
    counter(deleted.deleted_revision) &&
    BigInt(deleted.deleted_revision) === BigInt(cut.accepted_revision) + 1n &&
    deleted.accepted.partition === cut.accepted.partition &&
    counter(deleted.accepted.next_lsn) &&
    BigInt(deleted.accepted.next_lsn) > BigInt(cut.accepted.next_lsn)
  );
}

type HistoryResult = Extract<CatalogResponse, { history: unknown }>["history"];
export type HistoricalSource = Extract<HistoryResult, { source: unknown }>["source"];
export type HistoricalTables = Extract<HistoryResult, { listing: unknown }>["listing"];
export type HistoricalCoverage = Extract<HistoryResult, { coverage: unknown }>["coverage"];
export type HistoricalRead = Extract<CatalogRequest["action"], { history: unknown }>["history"];

type DefinitionsResult = Extract<CatalogResponse, { definitions: unknown }>["definitions"];
export type CatalogDefinitions = Extract<DefinitionsResult, { page: unknown }>["page"];
export type HistoricalDefinition = Extract<
  DefinitionsResult,
  { historical: unknown }
>["historical"];

/** Authorized, bounded metadata. None of these operations starts a data query. */
export class DataCatalog {
  async storage(
    binding: CatalogTable["metadata"]["binding"],
    signal?: AbortSignal,
  ): Promise<CatalogStorage> {
    const value = await this.call({ storage: binding }, signal);
    if (!("storage" in value)) throw new QueryError(0, "InvalidResponse");
    return value.storage;
  }
  private async call(
    action: CatalogRequest["action"],
    signal?: AbortSignal,
  ): Promise<CatalogResponse> {
    const body: CatalogRequest = { definition: readDefinition, action };
    if (!boundedQueryJson(body) || !validRequest(body))
      throw new QueryError(0, "InvalidCatalogRequest");
    return request(
      "/api/v1/catalog",
      (value: unknown): value is CatalogResponse =>
        boundedQueryJson(value, 262144) && validResponse(value),
      { body, signal },
    );
  }
  async historical(action: HistoricalRead, signal?: AbortSignal): Promise<HistoryResult> {
    const value = await this.call({ history: action }, signal);
    if (!("history" in value)) throw new QueryError(0, "InvalidResponse");
    return value.history;
  }
  async historicalTables(
    selector: string,
    namespace: number,
    after: HistoricalTables["next"] = null,
    signal?: AbortSignal,
  ): Promise<HistoricalTables> {
    const value = await this.historical({ list: { selector, namespace, after } }, signal);
    if (!("listing" in value)) throw new QueryError(0, "InvalidResponse");
    return value.listing;
  }
  async historicalSource(
    selector: string,
    object: string,
    signal?: AbortSignal,
  ): Promise<HistoricalSource> {
    const value = await this.historical({ source: { selector, object } }, signal);
    if (!("source" in value)) throw new QueryError(0, "InvalidResponse");
    return value.source;
  }
  async historicalCoverage(
    selector: string,
    object: string,
    kind: "definitions" | "locations",
    after: HistoricalCoverage["next"] = null,
    signal?: AbortSignal,
  ): Promise<HistoricalCoverage> {
    const input = { selector, object, after };
    const value = await this.historical(
      kind === "definitions" ? { definitions: input } : { locations: input },
      signal,
    );
    if (!("coverage" in value)) throw new QueryError(0, "InvalidResponse");
    return value.coverage;
  }
  async definitions(
    namespace: number,
    selector: string | null,
    cursor: CatalogDefinitions["next"] = null,
    signal?: AbortSignal,
  ): Promise<CatalogDefinitions> {
    const value = await this.call(
      { definitions: { list: { namespace, selector, cursor } } },
      signal,
    );
    if (!("definitions" in value) || !("page" in value.definitions))
      throw new QueryError(0, "InvalidResponse");
    return value.definitions.page;
  }
  async historicalDefinition(
    selector: string,
    namespace: number,
    name: string,
    signal?: AbortSignal,
  ): Promise<HistoricalDefinition> {
    const value = await this.call(
      { definitions: { historical: { selector, namespace, name } } },
      signal,
    );
    if (!("definitions" in value) || !("historical" in value.definitions))
      throw new QueryError(0, "InvalidResponse");
    return value.definitions.historical;
  }
  async describe(signal?: AbortSignal): Promise<CatalogDescription> {
    const value = await this.call({ describe: {} }, signal);
    if (!("catalog" in value) || !("description" in value.catalog))
      throw new QueryError(0, "InvalidResponse");
    return value.catalog.description;
  }
  async namespaces(
    cursor: CatalogNamespaces["next"] = null,
    signal?: AbortSignal,
  ): Promise<CatalogNamespaces> {
    const value = await this.call({ namespaces: cursor }, signal);
    if (!("catalog" in value) || !("namespaces" in value.catalog))
      throw new QueryError(0, "InvalidResponse");
    return value.catalog.namespaces;
  }
  async tables(
    namespace: number,
    cursor: CatalogTables["next"] = null,
    signal?: AbortSignal,
  ): Promise<CatalogTables> {
    const value = await this.call({ tables: { namespace, cursor } }, signal);
    if (!("catalog" in value) || !("tables" in value.catalog))
      throw new QueryError(0, "InvalidResponse");
    return value.catalog.tables;
  }
  async documentCollections(namespace: number, after: string | null, signal?: AbortSignal) {
    const value = await this.call({ document_collections: { namespace, after } }, signal);
    if (!("document_collections" in value)) throw new QueryError(0, "InvalidResponse");
    return value.document_collections;
  }
  async documentHead(selected: DocumentSelector, signal?: AbortSignal) {
    if (!/^[0-9a-f]{32}$/.test(selected.document) || /^0+$/.test(selected.document))
      throw new QueryError(0, "InvalidCatalogRequest");
    const value = await this.call({ document_head: selected }, signal);
    if (!("document_head" in value)) throw new QueryError(0, "InvalidResponse");
    const result = value.document_head;
    if (!matchesDocumentObservation(selected, result)) throw new QueryError(0, "InvalidResponse");
    return result;
  }
  async documentOperations(namespace: number, after: string | null, signal?: AbortSignal) {
    const value = await this.call({ document_operations: { namespace, after } }, signal);
    if (!("document_operations" in value)) throw new QueryError(0, "InvalidResponse");
    return value.document_operations;
  }
  async table(
    namespace: number,
    name: string,
    expected: CatalogEntry["interpretation"],
    signal?: AbortSignal,
  ): Promise<CatalogTable> {
    const value = await this.call({ table: { namespace, name, expected } }, signal);
    if (!("table" in value)) throw new QueryError(0, "InvalidResponse");
    return value.table;
  }
  async dependencies(
    selection: Extract<
      CatalogRequest["action"],
      { dependencies: unknown }
    >["dependencies"]["selection"],
    signal?: AbortSignal,
    cursor: CatalogDependencies["next"] = null,
  ) {
    const value = await this.call(
      { dependencies: { selection, authority: "dependent", cursor } },
      signal,
    );
    if (!("dependencies" in value)) throw new QueryError(0, "InvalidResponse");
    return value.dependencies;
  }
}
