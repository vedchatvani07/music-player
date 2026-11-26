/* Hallmark · genre: legal · macrostructure: Page · design-system: design.md */
import React from 'react';
import type { Metadata } from 'next';

export const metadata: Metadata = {
  title: 'Privacy Policy · MELØ',
  description: 'Privacy Policy and data protection terms for MELØ Music Player.',
};

export default function PrivacyPolicyPage() {
  return (
    <div className="max-w-4xl mx-auto px-6 py-12 text-zinc-300 space-y-8 font-sans">
      <div className="border-b border-white/10 pb-6">
        <h1 className="text-3xl font-extrabold text-white tracking-tight">Privacy Policy</h1>
        <p className="text-sm text-zinc-400 mt-1">Last Updated: September 2026 · MELØ Music Player</p>
      </div>

      <section className="space-y-3">
        <h2 className="text-xl font-bold text-white">1. Overview</h2>
        <p className="text-sm leading-relaxed">
          MELØ (&quot;we&quot;, &quot;us&quot;, or &quot;our&quot;) is a modern, open personal audio player designed with privacy by default. We do not sell, rent, or monetize your personal data. Your library, listening history, and local preferences remain under your control.
        </p>
      </section>

      <section className="space-y-3">
        <h2 className="text-xl font-bold text-white">2. Google OAuth &amp; Google Drive Permissions</h2>
        <p className="text-sm leading-relaxed">
          MELØ provides an optional cloud sync feature using Google Drive. When you choose to link your Google Account:
        </p>
        <ul className="list-disc pl-5 text-sm space-y-2 text-zinc-400">
          <li>
            <strong className="text-zinc-200">Google Drive AppData Scope (<code className="text-sky-400">drive.appdata</code>):</strong> We request access exclusively to MELØ&apos;s isolated Application Data folder in Google Drive. MELØ <strong>cannot</strong> read, view, modify, or delete any of your personal files, photos, or documents.
          </li>
          <li>
            <strong className="text-zinc-200">Basic Profile &amp; Email:</strong> Used solely to identify your account session and display your avatar/email inside the app settings.
          </li>
          <li>
            <strong className="text-zinc-200">Data Stored in Google Drive:</strong> We only store your encrypted/serialized playlist configuration, favorites list, and sync deltas. This file is stored in your private Google Drive and is never transferred to any third-party analytics or external database.
          </li>
        </ul>
      </section>

      <section className="space-y-3">
        <h2 className="text-xl font-bold text-white">3. Local Data Storage</h2>
        <p className="text-sm leading-relaxed">
          MELØ uses local SQLite / IndexedDB storage on your device for caching audio fragments, artwork, and offline playback. You can clear this data at any time via App Settings.
        </p>
      </section>

      <section className="space-y-3">
        <h2 className="text-xl font-bold text-white">4. Third-Party Audio Streaming</h2>
        <p className="text-sm leading-relaxed">
          When streaming music, playback requests connect directly to public audio stream providers (e.g. JioSaavn, YouTube, SoundCloud, Internet Archive) or via a local proxy daemon. We do not collect telemetry on what songs you listen to.
        </p>
      </section>

      <section className="space-y-3">
        <h2 className="text-xl font-bold text-white">5. Revoking Access</h2>
        <p className="text-sm leading-relaxed">
          You can revoke MELØ&apos;s access to your Google Account at any time by visiting{' '}
          <a
            href="https://myaccount.google.com/permissions"
            target="_blank"
            rel="noopener noreferrer"
            className="text-sky-400 underline hover:text-sky-300"
          >
            Google Account Permissions
          </a>{' '}
          or disconnecting Google Drive in the MELØ sync settings.
        </p>
      </section>

      <section className="space-y-3 border-t border-white/10 pt-6">
        <h2 className="text-lg font-bold text-white">Contact &amp; Inquiries</h2>
        <p className="text-sm text-zinc-400">
          For any privacy questions or requests regarding MELØ, you can reach out via your project GitHub repository issues.
        </p>
      </section>
    </div>
  );
}
