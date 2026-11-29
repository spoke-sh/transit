import { readFileSync } from "node:fs";
import assert from "node:assert/strict";
import { CatalogResponse } from "../../../packages/ts/transit-board-client/src/catalog-validators.js";

const response = JSON.parse(readFileSync(0, "utf8"));
assert(CatalogResponse(response));
const changed = structuredClone(response);
changed.document_head.observed.target.interpretation.object.object = 42;
assert(!CatalogResponse(changed));
assert(!CatalogResponse({ document_head: { ...response.document_head, private_value: "hidden" } }));
