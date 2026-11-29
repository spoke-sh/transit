import { writeFile } from "node:fs/promises";
import { expect, test } from "@playwright/test";

test("inspect the original Exchange and native effect after worker replacement", async ({
  page,
}) => {
  const pid = process.env.BOARD_CAPTURE_PID!;
  await page.goto(`/processes/${pid}?tab=station`);
  await page.getByLabel("Capture state KV", { exact: true }).fill(process.env.BOARD_CAPTURE_STATE!);
  await page.getByLabel("Capture ID", { exact: true }).fill(process.env.BOARD_CAPTURE_ID!);
  await page.getByRole("button", { name: "Inspect capture" }).click();
  const result = page.getByRole("region", { name: "Exchange capture" });
  await expect(result.getByText("complete", { exact: true })).toBeVisible();
  await expect(result.getByText("observed", { exact: true })).toBeVisible();
  await expect(result.locator("dt", { hasText: "Terminal status" }).locator("+ dd")).toHaveText(
    process.env.BOARD_CAPTURE_STATUS!,
  );
  await expect(result.getByText(process.env.BOARD_CAPTURE_DIGEST!, { exact: true })).toBeVisible();
  await writeFile(process.env.BOARD_CAPTURE_OBSERVED!, "seen", { flag: "wx" });
  await expect(result.getByText("Access to Exchange capture denied")).toBeVisible({
    timeout: 20_000,
  });
  await expect(result.getByText(process.env.BOARD_CAPTURE_DIGEST!, { exact: true })).toHaveCount(0);
  await expect(result.getByText("Disposition", { exact: true })).toHaveCount(0);
});
