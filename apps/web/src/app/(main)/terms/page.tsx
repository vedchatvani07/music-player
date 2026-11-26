/* Hallmark · genre: legal · macrostructure: Page · design-system: design.md */
import React from 'react';
import type { Metadata } from 'next';

export const metadata: Metadata = {
  title: 'Terms of Service · MELØ',
  description: 'Terms of Service for MELØ Music Player.',
};

export default function TermsOfServicePage() {
  return (
    <div className="max-w-4xl mx-auto px-6 py-12 text-zinc-300 space-y-8 font-sans">
      <div className="border-b border-white/10 pb-6">
        <h1 className="text-3xl font-extrabold text-white tracking-tight">Terms of Service</h1>
        <p className="text-sm text-zinc-400 mt-1">Last Updated: September 2026 · MELØ Music Player</p>
      </div>

      <section className="space-y-3">
        <h2 className="text-xl font-bold text-white">1. Acceptance of Terms</h2>
        <p className="text-sm leading-relaxed">
          By using MELØ Music Player (&quot;Application&quot;), you agree to these Terms of Service. If you do not agree, please discontinue using the Application.
        </p>
      </section>

      <section className="space-y-3">
        <h2 className="text-xl font-bold text-white">2. License &amp; Use</h2>
        <p className="text-sm leading-relaxed">
          MELØ is provided for personal, non-commercial media playback and organization. You are responsible for ensuring that your personal use of audio streams conforms to all applicable laws and third-party platform terms.
        </p>
      </section>

      <section className="space-y-3">
        <h2 className="text-xl font-bold text-white">3. Third-Party Services &amp; APIs</h2>
        <p className="text-sm leading-relaxed">
          The Application utilizes external APIs and providers including Google Drive API (for playlist backups) and public audio search indices. MELØ does not host, upload, or claim copyright ownership over any third-party music content streamed through the player.
        </p>
      </section>

      <section className="space-y-3">
        <h2 className="text-xl font-bold text-white">4. Disclaimer of Warranties</h2>
        <p className="text-sm leading-relaxed">
          MELØ is provided &quot;as is&quot; without warranty of any kind, express or implied. Under no circumstances shall the developers be liable for any data loss, service interruption, or damages arising from the use of the Application.
        </p>
      </section>

      <section className="space-y-3">
        <h2 className="text-xl font-bold text-white">5. Changes to Terms</h2>
        <p className="text-sm leading-relaxed">
          We reserve the right to modify these Terms at any time. Continued use of the Application constitutes your acceptance of any revisions.
        </p>
      </section>
    </div>
  );
}
