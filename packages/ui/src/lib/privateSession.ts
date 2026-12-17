// Session-scoped Private Session flag (intentionally never persisted across app restarts).
let privateSessionActive = false;

export function isPrivateSessionActive(): boolean {
  return privateSessionActive;
}

export function setPrivateSessionActive(enabled: boolean): void {
  privateSessionActive = Boolean(enabled);
}
