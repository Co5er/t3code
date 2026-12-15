// Keep the current desktop wire semantics. Only the platform-free modules
// enter the React 18 bundle, never the monorepo's second React installation.
export {
  readPairingAppLink,
  resolveRemotePairingTarget,
} from "../../packages/shared/src/remote.ts";
export { sortThreads } from "../../packages/client-runtime/src/state/threadSort.ts";
export { formatMessageTimestamp } from "../../apps/mobile/src/features/threads/messageTimestamp.ts";
