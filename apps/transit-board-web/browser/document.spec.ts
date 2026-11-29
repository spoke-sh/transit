import { expect, test } from "@playwright/test";
import { writeFileSync } from "node:fs";

test("a current grant revocation clears the displayed Document head", async ({ page, context }) => {
  const errors: string[] = [];
  page.on("pageerror", (error) => errors.push(error.message));
  await page.goto("/catalog");
  await page.getByText("Document collections", { exact: true }).click();
  const row = page.getByRole("row").filter({ hasText: "field_notes" });
  await row.getByText("Inspect a Document head", { exact: true }).click();
  await row.getByLabel("Document ID").fill("31".repeat(16));
  await row.getByRole("button", { name: "Inspect head" }).click();
  const head = page.getByRole("region", { name: "Document head", exact: true });
  await expect(head.getByText("Deleted", { exact: true })).toBeVisible();
  const denied = page.waitForResponse(
    (response) => response.url().endsWith("/api/v1/catalog") && response.status() === 403,
  );
  writeFileSync(process.env.BOARD_DOCUMENT_DISPLAYED!, "ready", { flag: "wx" });
  await denied;
  await expect(head.getByText("Deleted", { exact: true })).toHaveCount(0);
  await expect(head.getByText("Accepted log position", { exact: true })).toHaveCount(0);
  expect(errors).toEqual([]);
  expect(await context.cookies()).toEqual([]);
  expect(await page.evaluate(() => [localStorage.length, sessionStorage.length])).toEqual([0, 0]);
});
