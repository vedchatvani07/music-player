import { create } from 'zustand';

export type SolsticeMode = 'beatLock' | 'phaseMix' | 'smoothFade';

export interface SolsticeMixTelemetry {
  trackAId: string;
  trackBId: string;
  generation: number;
  mode: 'beatLock' | 'phaseMix';
  triggerPositionMs: number;
  overlapDurationSec: number;
  compactBadgeLabel: string;
}

export interface SolsticePlanResponse {
  mode: SolsticeMode;
  usedSolsticeAi: boolean;
  fallbackCode?: string | null;
  overlapDurationMs: number;
  triggerPositionMs: number;
  entryPositionMs: number;
  startOffsetBeforeEndMs: number;
  targetSpeedRatio: number;
  bpmA?: number | null;
  bpmB?: number | null;
  harmonicRatio?: number | null;
  compactBadgeLabel: string;
  statusLabel: string;
  reason: string;
  diagnostic?: string;
  generation?: number;
  trackAId?: string;
  trackBId?: string;
  cancelled?: boolean;
  trackADiag?: string;
  trackBDiag?: string;
}

interface SolsticeStoreState {
  /** Calm consumer status copy (null unless Solstice mode is active). Never contains raw errors. */
  solsticeConsumerStatus: string | null;
  /** Locked plan telemetry; emitted ONLY for real BEAT_LOCK / PHASE_MIX plans. */
  activeSolsticeMixTelemetry: SolsticeMixTelemetry | null;
  /** Single-line hidden diagnostic trace copied via Shift+Click / right-click on the status indicator. */
  lastSolsticeDiagnosticTrace: string;
  setSolsticeConsumerStatus: (status: string | null) => void;
  setActiveSolsticeMixTelemetry: (telemetry: SolsticeMixTelemetry | null) => void;
  setLastSolsticeDiagnosticTrace: (trace: string) => void;
  clearSolsticeState: () => void;
}

export const useSolsticeStore = create<SolsticeStoreState>((set) => ({
  solsticeConsumerStatus: null,
  activeSolsticeMixTelemetry: null,
  lastSolsticeDiagnosticTrace: '',
  setSolsticeConsumerStatus: (solsticeConsumerStatus) => set({ solsticeConsumerStatus }),
  setActiveSolsticeMixTelemetry: (activeSolsticeMixTelemetry) => set({ activeSolsticeMixTelemetry }),
  setLastSolsticeDiagnosticTrace: (lastSolsticeDiagnosticTrace) => set({ lastSolsticeDiagnosticTrace }),
  clearSolsticeState: () =>
    set({
      solsticeConsumerStatus: null,
      activeSolsticeMixTelemetry: null,
    }),
}));
