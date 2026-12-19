import type { Section } from "./catalog";

// The handbook publishes the tracked guides at their existing language routes.
export const sdkSections: Section[] = [
  {
    label: "SDK foundations",
    pages: [
      {
        source: "docs/handbook/reference/sdks.md",
        route: "reference/sdks",
        label: "Language SDKs",
      },
      {
        source: "docs/handbook/reference/callers.md",
        route: "reference/callers",
        label: "Caller semantics",
      },
      {
        source: "docs/handbook/reference/station.md",
        route: "reference/station",
        label: "Behaviors and supervision",
      },
    ],
  },
  {
    label: "Languages",
    pages: [
      { source: "docs/handbook/sdk-guides/zig.md", route: "sdks/zig", label: "Zig" },
      { source: "docs/handbook/sdk-guides/python.md", route: "sdks/python", label: "Python" },
      {
        source: "docs/handbook/sdk-guides/ts.md",
        route: "sdks/typescript",
        label: "TypeScript / Node.js",
      },
      { source: "docs/handbook/sdk-guides/rust.md", route: "sdks/rust", label: "Rust" },
      { source: "docs/handbook/sdk-guides/go.md", route: "sdks/go", label: "Go" },
      { source: "docs/handbook/sdk-guides/ruby.md", route: "sdks/ruby", label: "Ruby" },
      { source: "docs/handbook/sdk-guides/c.md", route: "sdks/c", label: "C" },
      { source: "docs/handbook/sdk-guides/cpp.md", route: "sdks/cpp", label: "C++" },
      { source: "docs/handbook/sdk-guides/java.md", route: "sdks/java", label: "Java" },
      { source: "docs/handbook/sdk-guides/dotnet.md", route: "sdks/dotnet", label: ".NET" },
      {
        source: "docs/handbook/sdk-guides/beam.md",
        route: "sdks/beam",
        label: "Erlang and Elixir",
      },
    ],
  },
];
