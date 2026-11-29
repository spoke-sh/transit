export const tabs = [
  "process",
  "mailbox",
  "outbox",
  "effects",
  "payloads",
  "history",
  "associations",
  "station",
] as const;
export type Tab = (typeof tabs)[number];
