import { expect, test } from "@playwright/test";

test("inspect a recovered actor by its declared control KV", async ({ page }) => {
  const pid = process.env.BOARD_ACTOR_PID!;
  await page.goto(`/processes/${pid}?tab=station`);
  await page.getByLabel("Control KV name", { exact: true }).fill("actor_control_small");
  await page.getByLabel("Inbox offset", { exact: true }).fill("0");
  await page.getByLabel("Journal group", { exact: true }).fill("31");
  await page.getByRole("button", { name: "Inspect actor", exact: true }).click();
  await expect(
    page.getByRole("heading", { name: `Station actor ${pid}`, exact: true }),
  ).toBeVisible();
  await expect(page.getByText(process.env.BOARD_ACTOR_DIGEST!, { exact: true })).toBeVisible();
  await expect(
    page.getByRole("table", { name: "Observed log positions" }).getByRole("row"),
  ).toHaveCount(4);
  await expect(page.getByRole("heading", { name: "inbox offset 0" })).toBeVisible();
  await expect(page.getByText("No group progress recorded.")).toBeVisible();
  await expect(page.getByText("1 completed · next turn 2")).toBeVisible();
  await page.getByLabel("Control KV name", { exact: true }).fill("different_control");
  await expect(page.getByRole("table", { name: "Observed log positions" })).toHaveCount(0);
});
