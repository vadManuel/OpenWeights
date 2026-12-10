import type { Store } from "./store";

/**
 * Accounts the phone hasn't synced in this long are deleted. Reinstalling the app makes
 * a new account, so old ones would otherwise sit here forever. A phone that does come
 * back gets its account recreated by its next snapshot upload (the token stays valid).
 */
export const ACCOUNT_RETENTION_DAYS = 90;

/** Deletes accounts not seen in `days`. Run daily from the cron trigger. Returns how many. */
export async function expireAccounts(store: Store, now: Date, days = ACCOUNT_RETENTION_DAYS): Promise<number> {
  const cutoff = new Date(now.getTime() - days * 86_400_000).toISOString();
  return store.deleteAccountsNotSeenSince(cutoff);
}
