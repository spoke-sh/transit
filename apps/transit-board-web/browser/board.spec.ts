import AxeBuilder from "@axe-core/playwright";
import { expect, test, type Response } from "@playwright/test";
const pid = process.env.BOARD_TEST_PID!;
const sink = process.env.BOARD_TEST_SINK!;
test("late storage responses cannot restore a hidden observation", async ({ page }) => {
  let release: (() => void) | undefined;
  let entered: (() => void) | undefined;
  const waiting = new Promise<void>((resolve) => {
    entered = resolve;
  });
  let first = true;
  await page.route("**/api/v1/storage", async (route) => {
    if (!first) return route.continue();
    first = false;
    const response = await route.fetch();
    await new Promise<void>((resolve) => {
      release = resolve;
      entered!();
    });
    await route.fulfill({ response });
  });
  await page.goto("/operations");
  await waiting;
  await page.evaluate(() => {
    Object.defineProperty(document, "hidden", { configurable: true, value: true });
    document.dispatchEvent(new Event("visibilitychange"));
  });
  release!();
  const capacity = page.getByRole("region", { name: "Capacity and allocation", exact: true });
  await expect(capacity).toHaveCount(0);
  await page.waitForTimeout(300);
  await expect(capacity).toHaveCount(0);
  await page.evaluate(() => {
    Object.defineProperty(document, "hidden", { configurable: true, value: false });
    document.dispatchEvent(new Event("visibilitychange"));
  });
  await expect(capacity).toBeVisible();
});
test("inspection-only deployment lands in Operations and explains missing connections", async ({
  page,
}) => {
  const dataRequests: string[] = [];
  page.on("request", (request) => {
    if (/\/api\/v1\/(catalog|sql-read|relational)$/.test(request.url()))
      dataRequests.push(request.url());
  });
  await page.goto("/?status=all&sort=pid");
  await expect(page).toHaveURL(/\/operations$/);
  await expect(page.getByRole("heading", { name: "Storage", exact: true })).toBeVisible();
  await expect(page.getByRole("heading", { name: "Declared dependencies" })).toHaveCount(0);
  await expect(page.getByRole("region", { name: "Relational worksheet" })).toHaveCount(0);
  const capacity = page.getByRole("region", { name: "Capacity and allocation", exact: true });
  await expect(capacity).toContainText("authority position");
  const tier = page.getByRole("region", { name: "Object storage tier", exact: true });
  if (process.env.BOARD_TEST_OBJECT_TIER === "1") {
    await expect(tier).toBeVisible();
    await expect(tier).toContainText("Pending upload bytes");
    await expect(tier).toContainText("Disk cache");
    await tier.getByRole("button", { name: "Pending upload bytes", exact: true }).click();
    await expect(page.getByRole("complementary", { name: "Inspector" })).toContainText("durable");
    await page.keyboard.press("Escape");
  } else {
    await expect(tier).toHaveCount(0);
  }
  await capacity
    .getByRole("table")
    .getByRole("button", { name: "Direct request allocation", exact: true })
    .click();
  await expect(page.getByRole("complementary", { name: "Inspector" })).toContainText(
    "Excludes process stacks",
  );
  await page.keyboard.press("Escape");
  await expect(
    capacity
      .getByRole("table")
      .getByRole("button", { name: "Direct request allocation", exact: true }),
  ).toBeFocused();
  expect(
    (await new AxeBuilder({ page }).withTags(["wcag2a", "wcag2aa", "wcag21aa"]).analyze())
      .violations,
  ).toEqual([]);
  await page.goto("/workbook");
  await expect(
    page.getByRole("heading", { name: "Workbook SQL connection is not configured" }),
  ).toBeVisible();
  await expect(page.getByRole("button", { name: "Retry read" })).toHaveCount(0);
  await expect(page.getByText(/Temporary session/)).toHaveCount(0);
  await page.waitForTimeout(5500);
  await page.getByRole("button", { name: "Check availability" }).click();
  await expect(page.getByRole("link", { name: "Open Operations" })).toBeVisible();
  await page.goto("/catalog");
  await expect(
    page.getByRole("heading", { name: "Catalog connection is not configured" }),
  ).toBeVisible();
  expect(dataRequests).toEqual([]);
});
test("real embedded UI explains kernel evidence and retains focus while polling", async ({
  page,
}) => {
  const errors: string[] = [];
  const scripts = new Map<string, Response>();
  page.on("pageerror", (error) => errors.push(error.message));
  page.on("response", (response) => {
    if (response.request().resourceType() === "script" && response.url().includes("/assets/"))
      scripts.set(response.url(), response);
  });
  await page.goto("/atlas");
  await expect(page.getByRole("heading", { name: "Relief atlas" })).toBeVisible();
  for (const group of [
    "operations",
    "catalog",
    "statements",
    "query-workspace",
    "live",
    "recovery",
  ])
    expect(
      [...scripts.keys()].some((url) => url.includes(`/assets/${group}-`)),
      `${group} should remain deferred`,
    ).toBe(false);
  const selection = page.getByRole("button", { name: `Select process ${pid}`, exact: true });
  await expect(selection).toBeVisible();
  await selection.focus();
  await page.waitForTimeout(5500);
  await expect(selection).toBeFocused();
  await selection.press("Enter");
  await expect(page.getByRole("heading", { name: `PID ${pid}`, exact: true })).toBeVisible();
  await expect(page.getByText("Consumed inputs", { exact: true })).toBeVisible();
  await page.goto(`/processes/${pid}`);
  await expect(page.getByText(/Blocked on input/)).toBeVisible();
  await expect(page.getByText("State revision", { exact: true })).toBeVisible();
  await page.getByRole("button", { name: "Arrivals", exact: true }).click();
  await expect(page.getByRole("cell", { name: "consumed", exact: true })).toBeVisible();
  await expect(page.getByRole("cell", { name: "pending", exact: true })).toBeVisible();
  await page.getByRole("button", { name: "Departures", exact: true }).click();
  await expect(
    page.getByRole("heading", { name: `Output ${process.env.BOARD_TEST_OUTPUT} → PID ${sink}` }),
  ).toBeVisible();
  await expect(page.getByText("output to admission", { exact: true })).toBeVisible();
  await page.getByRole("button", { name: "Effects", exact: true }).click();
  await expect(page.getByRole("heading", { name: /closed unknown/ })).toBeVisible();
  await expect(page.getByText(/Closure reason: abandoned/)).toBeVisible();
  const effectDetail = page.getByRole("alert", { name: "Effect diagnostic" });
  await expect(effectDetail).toContainText("explicitly closed reconciliation without a result");
  await expect(effectDetail).toContainText("effect.reconciliation_abandoned");
  await expect(effectDetail).not.toContainText("resume_exact");
  await page.getByRole("link", { name: "Journey", exact: true }).click();
  await expect(page.getByRole("heading", { name: `PID ${pid} · journey` })).toBeVisible();
  await expect(page.getByText("input to turn", { exact: true }).first()).toBeVisible();
  await page.reload(); // Nested routes and lazy assets open directly, too.
  await expect(page.getByRole("heading", { name: `PID ${pid} · journey` })).toBeVisible();
  await expect(page.getByText("input to turn", { exact: true }).first()).toBeVisible();
  expect(
    (await new AxeBuilder({ page }).withTags(["wcag2a", "wcag2aa", "wcag21aa"]).analyze())
      .violations,
  ).toEqual([]);
  await page.screenshot({ path: process.env.BOARD_SCREENSHOT, fullPage: true });
  expect(await page.evaluate(() => [localStorage.length, sessionStorage.length])).toEqual([0, 0]);
  expect(await page.context().cookies()).toEqual([]);
  await expect(page.getByLabel("Board access key")).toHaveCount(0);
  await expect(page.getByRole("button", { name: "Sign out" })).toHaveCount(0);
  expect(errors).toEqual([]);
  // Exercise the embedded module graph on cold entry, navigation and deep-link
  // reload. Chunking must not regress to a monolith or exhaust static handlers.
  expect(scripts.size).toBeGreaterThan(1);
  expect(scripts.size).toBeLessThanOrEqual(6);
  for (const response of scripts.values()) {
    expect(response.status(), response.url()).toBe(200);
    expect(response.headers()["content-type"]).toContain("javascript");
    expect((await response.body()).length, response.url()).toBeLessThan(900_000);
  }
});

test("state associations disclose resources without interpreting application data", async ({
  page,
}) => {
  await page.goto(`/processes/${sink}?tab=associations`);
  await expect(page.getByRole("heading", { name: "State associations" })).toBeVisible();
  const resource = process.env.BOARD_TEST_RESOURCE!;
  await page.getByRole("link", { name: `Resource ${resource}`, exact: true }).click();
  await expect(page.getByRole("heading", { name: "Relief atlas" })).toBeVisible();
  await page.getByRole("button", { name: `Select resource ${resource}`, exact: true }).click();
  await expect(
    page.getByRole("heading", { name: `Resource ${resource}`, exact: true }),
  ).toBeVisible();
  await expect(page.getByText("Application interpretation")).toHaveCount(0);
  await page.getByRole("button", { name: "Inspect records", exact: true }).click();
  const records = page.getByRole("region", { name: `Resource ${resource} records`, exact: true });
  await expect(
    records.getByText(`Source: writer PID ${sink}, entry revision`, { exact: false }),
  ).toHaveCount(3);
  // The API proof checks recognized framework declarations. The current atlas
  // exposes record identities and source revisions without application values.
  const sourceKeys = records.getByText("Source key", { exact: true });
  await expect(sourceKeys).toHaveCount(2);
  for (const key of await sourceKeys.all()) await key.click();
  for (const key of ["0073746174696f6e", "6170706c69636174696f6e"])
    await expect(records.getByText(key, { exact: true })).toBeVisible();
  await expect(records.getByText("station.genserver.v1", { exact: true })).toHaveCount(0);
});

test("opaque hostile payloads remain text, denial clears observations", async ({ page }) => {
  await page.goto(`/processes/${sink}`);
  await expect(page.getByRole("heading", { name: `PID ${sink}`, exact: true })).toBeVisible();
  await page.goto(`/processes/${process.env.BOARD_TEST_MALFORMED!}?tab=mailbox`);
  await expect(page.getByText(/Application interpretation/)).toHaveCount(0);
  await page.getByRole("group").filter({ hasText: "bytes" }).locator("summary").click();
  await expect(page.getByText("<script>window.pwned=true</script>", { exact: true })).toBeVisible();
  expect(await page.evaluate(() => "pwned" in window)).toBe(false);
  // The real service proof separately revokes Transit grants. Here the browser
  // exercises its error/clearing path without granting a test-only mutation API.
  await page.route("**/api/v1/processes/**", async (route) => {
    await route.fulfill({
      status: 403,
      contentType: "application/json",
      body: '{"err":"Forbidden"}',
    });
  });
  await page.getByRole("button", { name: "Refresh from start" }).click();
  await expect(page.getByText(/Transit denied inspection/)).toBeVisible();
  await expect(page.getByText("<script>window.pwned=true</script>", { exact: true })).toHaveCount(
    0,
  );
  await expect(page.getByRole("table")).toHaveCount(0);
  await page.unroute("**/api/v1/processes/**");
  await page.getByRole("button", { name: "Refresh from start" }).click();
  await expect(
    page.getByRole("table", { name: "Retained events in durable sequence order" }),
  ).toBeVisible();
  await expect(page.getByText(/Application interpretation/)).toHaveCount(0);
});

test("disconnection preserves an explicitly stale observation instead of an empty view", async ({
  page,
}) => {
  await page.goto(`/processes/${pid}`);
  const revision = page
    .locator(".facts > div")
    .filter({ hasText: "State revision" })
    .locator("strong");
  await expect(revision).toBeVisible();
  const observedRevision = await revision.innerText();
  await page.route("**/api/v1/processes/**", (route) =>
    route.fulfill({ status: 503, contentType: "application/json", body: '{"err":"Unavailable"}' }),
  );
  await expect(page.getByText(/Last observation remains below; it is stale/)).toBeVisible({
    timeout: 10000,
  });
  await expect(revision).toHaveText(observedRevision);
  await expect(page.getByText("Stale", { exact: true })).toBeVisible();
});

test("an unavailable initial connection can be retried without signing in", async ({ page }) => {
  await page.route("**/api/v1/deployment", (route) =>
    route.fulfill({ status: 503, contentType: "application/json", body: '{"err":"Unavailable"}' }),
  );
  await page.goto("/atlas");
  await expect(page.getByRole("heading", { name: "Board connection unavailable" })).toBeVisible();
  await expect(page.getByLabel("Board access key")).toHaveCount(0);
  await page.unroute("**/api/v1/deployment");
  await page.getByRole("button", { name: "Retry read" }).click();
  await expect(page.getByRole("heading", { name: "Relief atlas" })).toBeVisible();
  await expect(
    page.getByRole("button", { name: `Select process ${pid}`, exact: true }),
  ).toBeVisible();
});
