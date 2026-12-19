import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import type { Root } from "mdast";
import { visit } from "unist-util-visit";
import { pages } from "../catalog";
import { readSpecification, renderSpecification, specifications } from "./specs";
import { downloads } from "./downloads";

import { repository, sdkGuideUrl } from "./source";
export function pageContent(root: string, source: string): string {
  let text = readFileSync(path.join(root, source), "utf8");
  const spec = specifications.find((entry) => entry.page === source);
  if (spec) text += renderSpecification(readSpecification(root, spec.source));
  return text;
}

export function resolveLink(
  root: string,
  source: string,
  url: string,
  baseUrl: string,
  revision = "main",
): string {
  if (url.startsWith("https://github.com/spoke-sh/transit-sdks/")) {
    const [file, fragment] = url.split("#", 2);
    const language = pages.find((entry) => sdkGuideUrl(entry.source) === file);
    if (language) return `${baseUrl}${language.route}${fragment ? `#${fragment}` : ""}`;
  }
  if (/^(?:[a-z][a-z\d+.-]*:|\/|#)/i.test(url)) return url;
  const [file, fragment] = url.split("#", 2);
  const target = path.resolve(root, path.dirname(source), decodeURIComponent(file!));
  if (target !== root && !target.startsWith(root + path.sep))
    throw new Error(`${source}: link escapes repository: ${url}`);
  let relative = path.relative(root, target).split(path.sep).join("/");
  const physical = path.join(root, relative);
  if (!existsSync(physical)) throw new Error(`${source}: missing link ${url}`);
  if (existsSync(path.join(physical, "README.md")))
    relative = path.posix.join(relative, "README.md");
  const suffix = fragment ? `#${fragment}` : "";
  const page = pages.find((entry) => entry.source === relative);
  if (page) return `${baseUrl}${page.route}${suffix}`;
  const spec = downloads.find((entry) => entry.source === relative);
  // Downloads are files, not React-router pages. Docusaurus's pathname scheme
  // keeps ordinary navigation and base-path handling for these verified assets.
  if (spec) return `pathname://${baseUrl}specs/${spec.name}${suffix}`;
  const staticRoot = "docs/handbook/static/";
  if (relative.startsWith(staticRoot))
    return `pathname://${baseUrl}${relative.slice(staticRoot.length)}${suffix}`;
  return `${repository}/blob/${revision}/${relative}${suffix}`;
}

export function repositoryLinks(options: { root: string; baseUrl: string; revision?: string }) {
  return (tree: Root, file: { path: string }): void => {
    const source = path.relative(options.root, file.path).split(path.sep).join("/");
    visit(tree, ["link", "definition"], (node) => {
      if (node.type === "link" || node.type === "definition")
        node.url = resolveLink(options.root, source, node.url, options.baseUrl, options.revision);
    });
  };
}
