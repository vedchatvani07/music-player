import React from 'react';
import { ShieldCheck, X } from 'lucide-react';
import { AnimatePresence, motion } from 'framer-motion';

export const POLICY_ACCEPTED_STORAGE_KEY = 'melo_policy_accepted_v1';

export function hasAcceptedMeloPolicy(): boolean {
  if (typeof window === 'undefined' || !window.localStorage) return true;
  try {
    return window.localStorage.getItem(POLICY_ACCEPTED_STORAGE_KEY) === 'true';
  } catch {
    return false;
  }
}

export function markMeloPolicyAccepted(): void {
  if (typeof window === 'undefined' || !window.localStorage) return;
  try {
    window.localStorage.setItem(POLICY_ACCEPTED_STORAGE_KEY, 'true');
  } catch {}
}

interface PrivacyPolicyModalProps {
  isOpen: boolean;
  isGate?: boolean;
  onAccept?: () => void;
  onClose?: () => void;
}

const SECTIONS: ReadonlyArray<{ title: string; body: string }> = [
  {
    title: '1. Local-First Design & What Stays on Your Device',
    body: 'MELØ stores your listening history, downloaded audio tracks, playlists, and appearance preferences locally on your device. Everything works immediately without requiring an account.',
  },
  {
    title: '2. Optional Multi-Device Cloud Sync',
    body: 'If you choose to create an optional MELØ Cloud Sync account, we store only your email address, a securely hashed password, a recovery key verifier, and your synced favorites, playlists, followed artists, music taste, and display preferences so they stay aligned across your Desktop and Android devices.',
  },
  {
    title: '3. Wavelength Sessions',
    body: 'When you start or join a shared Wavelength listening room, only your chosen display name, playback state, and live room queue are relayed temporarily while the room is active. Room state is discarded when listeners leave.',
  },
  {
    title: '4. Fair Use & Third-Party Media Sources',
    body: 'MELØ does not host, upload, or distribute copyrighted audio files. Streaming metadata, lyrics, and public previews are fetched directly from public third-party catalogs for personal playback and offline caching. Users are responsible for complying with applicable copyright laws and third-party terms in their jurisdiction.',
  },
  {
    title: '5. No Ads, No Behavioral Tracking & Account Removal',
    body: 'MELØ contains zero advertisements, sells no personal information, and runs no third-party ad analytics. You can sign out or clear your local library and offline cache at any time in Settings.',
  },
];

export const PrivacyPolicyModal: React.FC<PrivacyPolicyModalProps> = ({
  isOpen,
  isGate = false,
  onAccept,
  onClose,
}) => {
  if (!isOpen) return null;

  return (
    <AnimatePresence>
      <div className="fixed inset-0 z-[140] flex items-center justify-center p-4 bg-black/85 backdrop-blur-xl select-none">
        <motion.div
          initial={{ opacity: 0, scale: 0.96, y: 10 }}
          animate={{ opacity: 1, scale: 1, y: 0 }}
          exit={{ opacity: 0, scale: 0.96, y: 10 }}
          transition={{ duration: 0.18 }}
          className="relative w-full max-w-xl max-h-[86vh] flex flex-col rounded-3xl bg-[#0A0A0F] border border-white/15 shadow-[0_24px_80px_rgba(0,0,0,0.9)] overflow-hidden"
        >
          <div className="flex items-center justify-between px-6 py-4 border-b border-white/10">
            <div className="flex items-center gap-3">
              <div className="w-9 h-9 rounded-2xl bg-white/10 border border-white/15 flex items-center justify-center">
                <ShieldCheck className="w-5 h-5 text-white" />
              </div>
              <div>
                <h2 className="text-base font-bold text-white tracking-tight">
                  Privacy Policy &amp; Terms of Use
                </h2>
                <p className="text-[11px] text-zinc-400">
                  MELØ v1.0.0 · Clear, local-first principles
                </p>
              </div>
            </div>
            {!isGate && onClose && (
              <button
                type="button"
                onClick={onClose}
                aria-label="Close Privacy Policy"
                className="p-2 rounded-full text-zinc-400 hover:text-white hover:bg-white/10 transition-colors cursor-pointer"
              >
                <X className="w-4 h-4" />
              </button>
            )}
          </div>

          <div className="flex-1 overflow-y-auto px-6 py-5 space-y-4">
            {SECTIONS.map((sec) => (
              <div
                key={sec.title}
                className="p-4 rounded-2xl bg-white/[0.03] border border-white/10 space-y-1.5"
              >
                <h3 className="text-xs font-bold text-white tracking-tight">
                  {sec.title}
                </h3>
                <p className="text-xs text-zinc-300 leading-relaxed">{sec.body}</p>
              </div>
            ))}
          </div>

          <div className="px-6 py-4 border-t border-white/10 bg-black/40 flex items-center justify-end gap-3">
            {isGate ? (
              <button
                type="button"
                onClick={() => {
                  markMeloPolicyAccepted();
                  onAccept?.();
                }}
                className="w-full py-3 rounded-2xl bg-white text-zinc-950 font-bold text-xs tracking-wide hover:bg-zinc-200 transition-colors cursor-pointer"
              >
                I Agree &amp; Continue
              </button>
            ) : (
              <button
                type="button"
                onClick={onClose}
                className="px-6 py-2.5 rounded-2xl bg-white/10 hover:bg-white/15 border border-white/15 text-white font-semibold text-xs transition-colors cursor-pointer"
              >
                Close
              </button>
            )}
          </div>
        </motion.div>
      </div>
    </AnimatePresence>
  );
};
