import { expect, test } from "@playwright/test";

test("inspect the original Exchange and native effect after worker replacement", async ({
  page,
}) => {
  const pid = process.env.BOARD_CAPTURE_PID!;
  await page.goto(`/processes/${pid}?tab=station`);
  await page.getByLabel("Capture state KV", { exact: true }).fill("actor_state_rpc");
  await page.getByLabel("Capture ID", { exact: true }).fill(process.env.BOARD_CAPTURE_ID!);
  await page.getByRole("button", { name: "Inspect capture" }).click();
  const result = page.getByRole("region", { name: "Exchange capture" });
  await expect(result.getByText("complete", { exact: true })).toBeVisible();
  await expect(result.getByText("observed", { exact: true })).toBeVisible();
  await expect(result.locator("dt", { hasText: "Terminal status" }).locator("+ dd")).toHaveText(
    "0",
  );
  await expect(result.getByText(process.env.BOARD_CAPTURE_DIGEST!, { exact: true })).toBeVisible();
  await page.getByLabel("Capture ID", { exact: true }).fill("9");
  await expect(result.getByText("Disposition", { exact: true })).toHaveCount(0);
});
