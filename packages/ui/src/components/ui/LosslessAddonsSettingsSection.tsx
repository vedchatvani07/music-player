import React, { useEffect, useState } from 'react';
import {
  ArrowDown,
  ArrowUp,
  FolderOpen,
  Headphones,
  Plus,
  RefreshCcw,
  Trash2,
} from 'lucide-react';
import { toast } from 'sonner';
import { useUIStore, type LosslessAddonEntry } from '../../store/useUIStore';
import {
  fetchActiveAudioOutputDevice,
  type AudioOutputDeviceInfo,
  type LosslessOutputPolicy,
} from '../../lib/audioOutputPolicy';
import {
  isExternalLosslessCoolingDown,
  openFlacFolder,
  pickFlacDownloadFolder,
  testExternalLosslessAddon,
} from '../../lib/externalLosslessAddon';

export const LosslessAddonsSettingsSection: React.FC = () => {
  const {
    losslessAddons,
    addLosslessAddon,
    updateLosslessAddonUrl,
    removeLosslessAddon,
    toggleLosslessAddon,
    reorderLosslessAddon,
    setLosslessAddonHealth,
    externalLosslessQuality,
    setExternalLosslessQuality,
    losslessOutputPolicy,
    setLosslessOutputPolicy,
    flacDownloadPath,
    setFlacDownloadPath,
  } = useUIStore();

  const [newAddonUrl, setNewAddonUrl] = useState('');
  const [editingId, setEditingId] = useState<string | null>(null);
  const [editingUrl, setEditingUrl] = useState('');
  const [checkingId, setCheckingId] = useState<string | null>(null);
  const [outputDevice, setOutputDevice] = useState<AudioOutputDeviceInfo | null>(null);

  useEffect(() => {
    let active = true;
    fetchActiveAudioOutputDevice(true)
      .then((info) => {
        if (active) setOutputDevice(info);
      })
      .catch(() => {});
    return () => {
      active = false;
    };
  }, []);

  const handleAddAddon = async () => {
    const trimmed = newAddonUrl.trim();
    if (!trimmed) return;
    const entry = addLosslessAddon(trimmed);
    if (!entry) {
      toast.error('Please enter a valid server URL.');
      return;
    }
    setNewAddonUrl('');
    toast.success('Lossless server added');
    await handleCheckAddon(entry);
  };

  const handleSaveEdit = async (entry: LosslessAddonEntry) => {
    const trimmed = editingUrl.trim();
    if (!trimmed) return;
    updateLosslessAddonUrl(entry.id, trimmed);
    setEditingId(null);
    setEditingUrl('');
    toast.success('Server URL updated');
  };

  const handleCheckAddon = async (entry: LosslessAddonEntry) => {
    setCheckingId(entry.id);
    try {
      const res = await testExternalLosslessAddon(entry.url);
      setLosslessAddonHealth(entry.id, {
        name: res.name || entry.name,
        healthStatus: res.status,
        healthMessage: res.error || res.statusLabel,
        isBitchordAuth: res.isBitchordAuth,
        lastCheckedAt: Date.now(),
      });
      if (res.ok) {
        toast.success(`${res.name || 'Lossless server'}: Healthy`);
      } else {
        toast.error(res.error || res.statusLabel);
      }
    } finally {
      setCheckingId(null);
    }
  };

  const handleSelectDownloadFolder = async () => {
    try {
      const folder = await pickFlacDownloadFolder();
      if (folder) {
        setFlacDownloadPath(folder);
        toast.success('FLAC download folder updated');
      }
    } catch {
      toast.error('Could not open folder picker');
    }
  };

  const statusTextFor = (addon: LosslessAddonEntry): string => {
    if (checkingId === addon.id) return 'Checking...';
    if (isExternalLosslessCoolingDown(addon.url)) return 'Cooling down';
    switch (addon.healthStatus) {
      case 'healthy':
        return 'Healthy';
      case 'auth_required':
        return 'Auth Required';
      case 'unreachable':
        return 'Unreachable';
      default:
        return 'Unchecked';
    }
  };

  return (
    <div className="p-3.5 rounded-xl bg-white/5 border border-white/10 space-y-3.5">
      <div className="flex items-start justify-between gap-2">
        <div>
          <span className="text-zinc-100 font-semibold block">Lossless Addons</span>
          <p className="text-[11px] text-zinc-400 leading-relaxed mt-0.5">
            Add compatible community server URLs in priority order. If one is busy or unavailable, MELØ seamlessly falls back down your list and then to YouTube Music.
          </p>
        </div>
        <span className="px-2 py-0.5 rounded-md bg-white/5 border border-white/10 text-[10px] font-medium text-zinc-300 shrink-0">
          {losslessAddons.filter((a) => a.enabled).length} active
        </span>
      </div>

      {/* Add URL Row */}
      <div className="flex gap-2">
        <input
          type="url"
          value={newAddonUrl}
          onChange={(e) => setNewAddonUrl(e.target.value)}
          onKeyDown={(e) => {
            if (e.key === 'Enter') {
              e.preventDefault();
              void handleAddAddon();
            }
          }}
          placeholder="https://your-server.example/prefix?token=..."
          className="flex-1 bg-zinc-950/70 border border-white/10 rounded-lg px-2.5 py-1.5 text-[11px] text-zinc-100 placeholder:text-zinc-500 focus:outline-none focus:border-white/30"
        />
        <button
          type="button"
          onClick={() => void handleAddAddon()}
          disabled={!newAddonUrl.trim()}
          className="px-3 py-1.5 rounded-lg bg-white/10 hover:bg-white/15 border border-white/15 text-[11px] font-semibold text-white inline-flex items-center gap-1 transition-colors disabled:opacity-40 cursor-pointer"
        >
          <Plus className="w-3.5 h-3.5" />
          <span>Add</span>
        </button>
      </div>

      {/* Priority List */}
      {losslessAddons.length === 0 ? (
        <div className="px-3 py-2.5 rounded-lg bg-zinc-950/40 border border-white/5 text-[11px] text-zinc-400">
          No external lossless servers configured. Streaming defaults to standard high-efficiency YouTube Music &amp; JioSaavn sources.
        </div>
      ) : (
        <div className="space-y-2">
          {losslessAddons.map((addon, idx) => {
            const isEditing = editingId === addon.id;
            const statusText = statusTextFor(addon);
            return (
              <div
                key={addon.id}
                className="p-2.5 rounded-lg bg-zinc-950/60 border border-white/10 space-y-2"
              >
                <div className="flex items-center justify-between gap-2">
                  <div className="flex items-center gap-2 min-w-0">
                    <button
                      type="button"
                      onClick={() => toggleLosslessAddon(addon.id)}
                      title={addon.enabled ? 'Disable server' : 'Enable server'}
                      className={`w-8 h-4 rounded-full p-0.5 transition-colors cursor-pointer shrink-0 ${
                        addon.enabled ? 'bg-zinc-200' : 'bg-zinc-700'
                      }`}
                    >
                      <div
                        className={`w-3 h-3 rounded-full bg-zinc-950 transition-transform ${
                          addon.enabled ? 'translate-x-4' : 'translate-x-0'
                        }`}
                      />
                    </button>
                    <div className="min-w-0">
                      <div className="flex items-center gap-1.5">
                        <span className="text-[11px] font-semibold text-zinc-100 truncate">
                          {addon.name || `Server ${idx + 1}`}
                        </span>
                        <span className="px-1.5 py-0.5 rounded bg-white/5 border border-white/10 text-[9px] font-medium text-zinc-300 shrink-0">
                          {statusText}
                        </span>
                      </div>
                      {!isEditing && (
                        <p className="text-[10px] text-zinc-400 truncate mt-0.5">{addon.url}</p>
                      )}
                    </div>
                  </div>

                  <div className="flex items-center gap-1 shrink-0">
                    <button
                      type="button"
                      disabled={idx === 0}
                      onClick={() => reorderLosslessAddon(idx, idx - 1)}
                      title="Move priority up"
                      className="p-1 rounded bg-white/5 hover:bg-white/10 text-zinc-300 disabled:opacity-30 cursor-pointer"
                    >
                      <ArrowUp className="w-3 h-3" />
                    </button>
                    <button
                      type="button"
                      disabled={idx === losslessAddons.length - 1}
                      onClick={() => reorderLosslessAddon(idx, idx + 1)}
                      title="Move priority down"
                      className="p-1 rounded bg-white/5 hover:bg-white/10 text-zinc-300 disabled:opacity-30 cursor-pointer"
                    >
                      <ArrowDown className="w-3 h-3" />
                    </button>
                    <button
                      type="button"
                      onClick={() => void handleCheckAddon(addon)}
                      disabled={checkingId === addon.id}
                      title="Check server health"
                      className="px-2 py-1 rounded bg-white/5 hover:bg-white/10 border border-white/10 text-[10px] text-zinc-200 inline-flex items-center gap-1 cursor-pointer"
                    >
                      <RefreshCcw className={`w-3 h-3 ${checkingId === addon.id ? 'animate-spin' : ''}`} />
                      <span>Check</span>
                    </button>
                    <button
                      type="button"
                      onClick={() => {
                        if (isEditing) {
                          setEditingId(null);
                          setEditingUrl('');
                        } else {
                          setEditingId(addon.id);
                          setEditingUrl(addon.url);
                        }
                      }}
                      className="px-2 py-1 rounded bg-white/5 hover:bg-white/10 border border-white/10 text-[10px] text-zinc-300 cursor-pointer"
                    >
                      {isEditing ? 'Cancel' : 'Edit'}
                    </button>
                    <button
                      type="button"
                      onClick={() => removeLosslessAddon(addon.id)}
                      title="Remove server"
                      className="p-1 rounded bg-white/5 hover:bg-white/10 text-zinc-400 hover:text-zinc-100 cursor-pointer"
                    >
                      <Trash2 className="w-3 h-3" />
                    </button>
                  </div>
                </div>

                {isEditing && (
                  <div className="flex gap-2">
                    <input
                      type="url"
                      value={editingUrl}
                      onChange={(e) => setEditingUrl(e.target.value)}
                      className="flex-1 bg-black/50 border border-white/15 rounded-lg px-2 py-1 text-[11px] text-zinc-100 focus:outline-none focus:border-white/30"
                    />
                    <button
                      type="button"
                      onClick={() => void handleSaveEdit(addon)}
                      className="px-2.5 py-1 rounded-lg bg-white/15 hover:bg-white/20 text-[11px] font-semibold text-white cursor-pointer"
                    >
                      Save
                    </button>
                  </div>
                )}

                {addon.isBitchordAuth && addon.healthMessage && (
                  <p className="text-[10px] text-zinc-400 leading-relaxed">
                    {addon.healthMessage}
                  </p>
                )}
              </div>
            );
          })}
        </div>
      )}

      {/* Audio Quality Selector */}
      <div className="flex items-center justify-between pt-2 border-t border-white/10">
        <div>
          <span className="text-zinc-200 font-medium block text-[11px]">Target Quality</span>
          <span className="text-[10px] text-zinc-400">Requested from enabled lossless servers</span>
        </div>
        <div className="flex gap-1.5">
          {(['HIGH', 'LOSSLESS'] as const).map((q) => (
            <button
              key={q}
              type="button"
              onClick={() => setExternalLosslessQuality(q)}
              className={`px-2.5 py-1 rounded-lg text-[10px] font-semibold border transition-colors cursor-pointer ${
                externalLosslessQuality === q
                  ? 'bg-white/15 border-white/30 text-white'
                  : 'bg-white/[0.03] border-white/10 text-zinc-400 hover:text-zinc-200'
              }`}
            >
              {q === 'HIGH' ? 'High (Fast)' : 'Lossless (FLAC)'}
            </button>
          ))}
        </div>
      </div>

      {/* Output-Aware Lossless Gating */}
      <div className="space-y-2 pt-2 border-t border-white/10">
        <div className="flex items-center justify-between gap-2">
          <div className="flex items-center gap-1.5">
            <Headphones className="w-3.5 h-3.5 text-zinc-300" />
            <span className="text-zinc-200 font-medium text-[11px]">Output-Aware Lossless Gating</span>
          </div>
          {outputDevice && (
            <span className="text-[10px] text-zinc-400 truncate max-w-[200px]" title={outputDevice.name}>
              {outputDevice.displayLabel}
            </span>
          )}
        </div>
        <p className="text-[10px] text-zinc-400 leading-relaxed">
          Automatically avoids requesting heavy lossless streams on standard speakers or standard Bluetooth audio unless wired headphones or a USB DAC are detected.
        </p>
        <div className="grid grid-cols-3 gap-1.5">
          {([
            { id: 'auto', label: 'Auto · Wired/DAC' },
            { id: 'always', label: 'Always' },
            { id: 'off', label: 'Off' },
          ] as { id: LosslessOutputPolicy; label: string }[]).map((opt) => (
            <button
              key={opt.id}
              type="button"
              onClick={() => setLosslessOutputPolicy(opt.id)}
              className={`py-1.5 px-2 rounded-lg text-[10px] font-semibold border transition-colors cursor-pointer ${
                losslessOutputPolicy === opt.id
                  ? 'bg-white/15 border-white/30 text-white'
                  : 'bg-white/[0.03] border-white/10 text-zinc-400 hover:text-zinc-200'
              }`}
            >
              {opt.label}
            </button>
          ))}
        </div>
      </div>

      {/* FLAC / Offline Download Folder */}
      <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-2 pt-2 border-t border-white/10">
        <div className="min-w-0 flex-1">
          <span className="text-zinc-200 font-medium block text-[11px]">Download Folder</span>
          <span
            className="text-[10px] text-zinc-400 truncate block max-w-[260px]"
            title={flacDownloadPath || 'Downloads\\MELØ FLAC'}
          >
            {flacDownloadPath || 'Downloads\\MELØ FLAC'}
          </span>
        </div>
        <div className="flex items-center gap-1.5 shrink-0">
          <button
            type="button"
            onClick={() => void handleSelectDownloadFolder()}
            className="px-2.5 py-1.5 rounded-lg bg-white/10 hover:bg-white/15 border border-white/15 text-[11px] font-semibold text-zinc-100 inline-flex items-center gap-1.5 cursor-pointer"
          >
            <FolderOpen className="w-3.5 h-3.5" />
            <span>Change</span>
          </button>
          <button
            type="button"
            onClick={() => void openFlacFolder(flacDownloadPath)}
            className="px-2.5 py-1.5 rounded-lg bg-white/5 hover:bg-white/10 border border-white/10 text-[11px] font-medium text-zinc-300 hover:text-white cursor-pointer"
          >
            Open
          </button>
          {flacDownloadPath && (
            <button
              type="button"
              onClick={() => {
                setFlacDownloadPath(null);
                toast.info('Reset to default Downloads folder');
              }}
              className="px-2 py-1.5 rounded-lg bg-white/5 hover:bg-white/10 border border-white/10 text-[11px] text-zinc-400 hover:text-white cursor-pointer"
            >
              Reset
            </button>
          )}
        </div>
      </div>
    </div>
  );
};
