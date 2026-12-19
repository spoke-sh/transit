import snapshot from "../sdk-guides/sources.json";

export const repository = "https://github.com/spoke-sh/transit";

export function sdkGuideUrl(source: string): string | undefined {
  const language = /^docs\/handbook\/sdk-guides\/(\w+)\.md$/.exec(source)?.[1];
  if (language)
    return `https://github.com/spoke-sh/transit-sdks/blob/${snapshot.revision}/sdks/${language}/README.md`;
  return undefined;
}
