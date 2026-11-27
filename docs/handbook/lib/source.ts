// Source paths in the catalog and public routes stay stable across the repository move.
export const repository = "https://github.com/spoke-sh/transit";
const sdkRepository = "https://github.com/spoke-sh/transit-sdks";
import pin from "../../../build/sdk-source.json";
export const sdkRevision = process.env.TRANSIT_DOCS_SDK_REVISION || pin.revision;
if (sdkRevision && !/^[0-9a-f]{40}$/.test(sdkRevision))
  throw new Error("TRANSIT_DOCS_SDK_REVISION must be a full commit");

export function sdkOwns(source: string): boolean {
  return /^(sdks|bindings|tests\/(sdk|performance\/sdk)|examples\/(station-sdk|go-client))(\/|$)/.test(
    source,
  );
}

export function physicalSource(source: string, sdk = sdkOwns(source)): string {
  return sdkRevision && sdk ? `handbook-sdk-input/${sdkRevision}/${source}` : source;
}

export function logicalSource(physical: string): string {
  const prefix = `handbook-sdk-input/${sdkRevision}/`;
  return sdkRevision && physical.startsWith(prefix) ? physical.slice(prefix.length) : physical;
}

export function sourceUrl(source: string, revision: string, sdk = sdkOwns(source)): string {
  if (sdk && sdkRevision) return `${sdkRepository}/blob/${sdkRevision}/${source}`;
  return `${repository}/blob/${revision}/${source}`;
}
