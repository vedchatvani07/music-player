import React, { useMemo } from 'react';
import { createPortal } from 'react-dom';
import { Copy, QrCode, X } from 'lucide-react';
import { toast } from 'sonner';

interface QrVersionSpec {
  version: number;
  totalCodewords: number;
  ecPerBlock: number;
  g1Blocks: number;
  g1Data: number;
  g2Blocks: number;
  g2Data: number;
  alignments: number[];
}

const QR_SPECS: QrVersionSpec[] = [
  { version: 1, totalCodewords: 26, ecPerBlock: 7, g1Blocks: 1, g1Data: 19, g2Blocks: 0, g2Data: 0, alignments: [] },
  { version: 2, totalCodewords: 44, ecPerBlock: 10, g1Blocks: 1, g1Data: 34, g2Blocks: 0, g2Data: 0, alignments: [6, 18] },
  { version: 3, totalCodewords: 70, ecPerBlock: 15, g1Blocks: 1, g1Data: 55, g2Blocks: 0, g2Data: 0, alignments: [6, 22] },
  { version: 4, totalCodewords: 100, ecPerBlock: 20, g1Blocks: 1, g1Data: 80, g2Blocks: 0, g2Data: 0, alignments: [6, 26] },
  { version: 5, totalCodewords: 134, ecPerBlock: 26, g1Blocks: 1, g1Data: 108, g2Blocks: 0, g2Data: 0, alignments: [6, 30] },
  { version: 6, totalCodewords: 172, ecPerBlock: 18, g1Blocks: 2, g1Data: 68, g2Blocks: 0, g2Data: 0, alignments: [6, 34] },
  { version: 7, totalCodewords: 196, ecPerBlock: 20, g1Blocks: 2, g1Data: 78, g2Blocks: 0, g2Data: 0, alignments: [6, 22, 38] },
  { version: 8, totalCodewords: 242, ecPerBlock: 24, g1Blocks: 2, g1Data: 97, g2Blocks: 0, g2Data: 0, alignments: [6, 24, 42] },
  { version: 9, totalCodewords: 292, ecPerBlock: 30, g1Blocks: 2, g1Data: 116, g2Blocks: 0, g2Data: 0, alignments: [6, 26, 46] },
  { version: 10, totalCodewords: 346, ecPerBlock: 18, g1Blocks: 2, g1Data: 68, g2Blocks: 2, g2Data: 69, alignments: [6, 28, 50] },
  { version: 11, totalCodewords: 404, ecPerBlock: 20, g1Blocks: 4, g1Data: 81, g2Blocks: 0, g2Data: 0, alignments: [6, 30, 54] },
  { version: 12, totalCodewords: 466, ecPerBlock: 24, g1Blocks: 2, g1Data: 92, g2Blocks: 2, g2Data: 93, alignments: [6, 32, 58] },
  { version: 13, totalCodewords: 532, ecPerBlock: 26, g1Blocks: 4, g1Data: 107, g2Blocks: 0, g2Data: 0, alignments: [6, 34, 62] },
  { version: 14, totalCodewords: 581, ecPerBlock: 30, g1Blocks: 3, g1Data: 115, g2Blocks: 1, g2Data: 116, alignments: [6, 26, 46, 66] },
  { version: 15, totalCodewords: 655, ecPerBlock: 22, g1Blocks: 5, g1Data: 87, g2Blocks: 1, g2Data: 88, alignments: [6, 26, 48, 70] },
  { version: 16, totalCodewords: 733, ecPerBlock: 24, g1Blocks: 5, g1Data: 98, g2Blocks: 1, g2Data: 99, alignments: [6, 26, 50, 74] },
  { version: 17, totalCodewords: 815, ecPerBlock: 28, g1Blocks: 1, g1Data: 107, g2Blocks: 5, g2Data: 108, alignments: [6, 30, 54, 78] },
  { version: 18, totalCodewords: 901, ecPerBlock: 30, g1Blocks: 5, g1Data: 120, g2Blocks: 1, g2Data: 121, alignments: [6, 30, 56, 82] },
  { version: 19, totalCodewords: 991, ecPerBlock: 28, g1Blocks: 3, g1Data: 113, g2Blocks: 4, g2Data: 114, alignments: [6, 30, 58, 86] },
  { version: 20, totalCodewords: 1085, ecPerBlock: 28, g1Blocks: 3, g1Data: 107, g2Blocks: 5, g2Data: 108, alignments: [6, 34, 62, 90] },
  { version: 21, totalCodewords: 1156, ecPerBlock: 28, g1Blocks: 4, g1Data: 116, g2Blocks: 4, g2Data: 117, alignments: [6, 28, 50, 72, 94] },
  { version: 22, totalCodewords: 1258, ecPerBlock: 28, g1Blocks: 2, g1Data: 111, g2Blocks: 7, g2Data: 112, alignments: [6, 26, 50, 74, 98] },
  { version: 23, totalCodewords: 1364, ecPerBlock: 30, g1Blocks: 4, g1Data: 121, g2Blocks: 5, g2Data: 122, alignments: [6, 30, 54, 78, 102] },
  { version: 24, totalCodewords: 1474, ecPerBlock: 30, g1Blocks: 6, g1Data: 117, g2Blocks: 4, g2Data: 118, alignments: [6, 28, 54, 80, 106] },
  { version: 25, totalCodewords: 1588, ecPerBlock: 26, g1Blocks: 8, g1Data: 106, g2Blocks: 4, g2Data: 107, alignments: [6, 32, 58, 84, 110] },
];

export interface QrMatrixResult {
  version: number;
  size: number;
  modules: boolean[][];
}

function gfMultiply(x: number, y: number): number {
  let z = 0;
  for (let i = 7; i >= 0; i -= 1) {
    z = (z << 1) ^ ((z >> 7) * 0x11d);
    z ^= ((y >> i) & 1) * x;
  }
  return z;
}

function rsComputeDivisor(degree: number): number[] {
  const res = new Array<number>(degree).fill(0);
  res[degree - 1] = 1;
  let root = 1;
  for (let i = 0; i < degree; i += 1) {
    for (let j = 0; j < degree; j += 1) {
      res[j] = gfMultiply(res[j], root);
      if (j + 1 < degree) res[j] ^= res[j + 1];
    }
    root = gfMultiply(root, 0x02);
  }
  return res;
}

function rsComputeRemainder(data: number[], divisor: number[]): number[] {
  const res = new Array<number>(divisor.length).fill(0);
  for (const b of data) {
    const factor = b ^ res[0];
    for (let i = 0; i < res.length - 1; i += 1) {
      res[i] = res[i + 1];
    }
    res[res.length - 1] = 0;
    for (let i = 0; i < divisor.length; i += 1) {
      res[i] ^= gfMultiply(divisor[i], factor);
    }
  }
  return res;
}

export function encodeQrMatrix(input: string): QrMatrixResult {
  const bytes = new TextEncoder().encode(input);
  let spec: QrVersionSpec | null = null;
  for (const candidate of QR_SPECS) {
    const dataCw = candidate.g1Blocks * candidate.g1Data + candidate.g2Blocks * candidate.g2Data;
    const lenBits = candidate.version <= 9 ? 8 : 16;
    if (4 + lenBits + bytes.length * 8 <= dataCw * 8) {
      spec = candidate;
      break;
    }
  }
  if (!spec) {
    throw new Error(`QR payload exceeds max Version 25 capacity (${bytes.length} bytes)`);
  }

  const dataCw = spec.g1Blocks * spec.g1Data + spec.g2Blocks * spec.g2Data;
  const bits: number[] = [];
  const pushBits = (val: number, len: number) => {
    for (let i = len - 1; i >= 0; i -= 1) bits.push((val >> i) & 1);
  };
  pushBits(0x4, 4);
  pushBits(bytes.length, spec.version <= 9 ? 8 : 16);
  for (const b of bytes) pushBits(b, 8);
  const term = Math.min(4, dataCw * 8 - bits.length);
  pushBits(0, term);
  while (bits.length % 8 !== 0) bits.push(0);

  const codewords: number[] = [];
  for (let i = 0; i < bits.length; i += 8) {
    let cw = 0;
    for (let j = 0; j < 8; j += 1) cw = (cw << 1) | bits[i + j];
    codewords.push(cw);
  }
  const padBytes = [0xec, 0x11];
  let padIdx = 0;
  while (codewords.length < dataCw) {
    codewords.push(padBytes[padIdx % 2]);
    padIdx += 1;
  }

  const divisor = rsComputeDivisor(spec.ecPerBlock);
  const blocks: number[][] = [];
  const ecBlocks: number[][] = [];
  let offset = 0;
  for (let i = 0; i < spec.g1Blocks; i += 1) {
    const blk = codewords.slice(offset, offset + spec.g1Data);
    offset += spec.g1Data;
    blocks.push(blk);
    ecBlocks.push(rsComputeRemainder(blk, divisor));
  }
  for (let i = 0; i < spec.g2Blocks; i += 1) {
    const blk = codewords.slice(offset, offset + spec.g2Data);
    offset += spec.g2Data;
    blocks.push(blk);
    ecBlocks.push(rsComputeRemainder(blk, divisor));
  }

  const interleaved: number[] = [];
  const maxLen = Math.max(spec.g1Data, spec.g2Data);
  for (let col = 0; col < maxLen; col += 1) {
    for (const blk of blocks) {
      if (col < blk.length) interleaved.push(blk[col]);
    }
  }
  for (let col = 0; col < spec.ecPerBlock; col += 1) {
    for (const ec of ecBlocks) {
      interleaved.push(ec[col]);
    }
  }

  const size = 17 + spec.version * 4;
  const isFunc = Array.from({ length: size }, () => new Array<boolean>(size).fill(false));
  const base = Array.from({ length: size }, () => new Array<boolean>(size).fill(false));
  const setMod = (r: number, c: number, dark: boolean) => {
    if (r < 0 || r >= size || c < 0 || c >= size) return;
    base[r][c] = dark;
    isFunc[r][c] = true;
  };

  for (let i = 0; i < size; i += 1) {
    setMod(6, i, i % 2 === 0);
    setMod(i, 6, i % 2 === 0);
  }
  const drawFinder = (top: number, left: number) => {
    for (let dy = -1; dy <= 7; dy += 1) {
      for (let dx = -1; dx <= 7; dx += 1) {
        const dist = Math.max(Math.abs(dy - 3), Math.abs(dx - 3));
        setMod(top + dy, left + dx, dist !== 2 && dist !== 4);
      }
    }
  };
  drawFinder(0, 0);
  drawFinder(0, size - 7);
  drawFinder(size - 7, 0);

  const pos = spec.alignments;
  for (let i = 0; i < pos.length; i += 1) {
    for (let j = 0; j < pos.length; j += 1) {
      if ((i === 0 && j === 0) || (i === 0 && j === pos.length - 1) || (i === pos.length - 1 && j === 0)) {
        continue;
      }
      const cy = pos[i];
      const cx = pos[j];
      for (let dy = -2; dy <= 2; dy += 1) {
        for (let dx = -2; dx <= 2; dx += 1) {
          setMod(cy + dy, cx + dx, Math.max(Math.abs(dy), Math.abs(dx)) !== 1);
        }
      }
    }
  }

  for (let i = 0; i <= 8; i += 1) {
    if (i !== 6) {
      setMod(8, i, false);
      setMod(i, 8, false);
    }
  }
  for (let i = 0; i < 8; i += 1) {
    setMod(8, size - 1 - i, false);
    if (i < 7) setMod(size - 1 - i, 8, false);
  }
  setMod(size - 8, 8, true);

  if (spec.version >= 7) {
    let rem = spec.version;
    for (let i = 0; i < 12; i += 1) rem = (rem << 1) ^ ((rem >> 11) * 0x1f25);
    const vBits = (spec.version << 12) | rem;
    for (let i = 0; i < 18; i += 1) {
      const dark = ((vBits >> i) & 1) === 1;
      const a = size - 11 + (i % 3);
      const b = Math.floor(i / 3);
      setMod(a, b, dark);
      setMod(b, a, dark);
    }
  }

  let bitIdx = 0;
  const totalBits = interleaved.length * 8;
  let upward = true;
  for (let right = size - 1; right >= 1; right -= 2) {
    if (right === 6) right = 5;
    for (let vert = 0; vert < size; vert += 1) {
      const r = upward ? size - 1 - vert : vert;
      for (let j = 0; j < 2; j += 1) {
        const c = right - j;
        if (!isFunc[r][c]) {
          let dark = false;
          if (bitIdx < totalBits) {
            dark = ((interleaved[bitIdx >> 3] >> (7 - (bitIdx & 7))) & 1) === 1;
            bitIdx += 1;
          }
          base[r][c] = dark;
        }
      }
    }
    upward = !upward;
  }

  const drawFormatBits = (grid: boolean[][], mask: number) => {
    const data = (1 << 3) | mask;
    let rem = data;
    for (let i = 0; i < 10; i += 1) rem = (rem << 1) ^ ((rem >> 9) * 0x537);
    const fmt = ((data << 10) | rem) ^ 0x5412;
    for (let i = 0; i <= 5; i += 1) grid[8][i] = ((fmt >> i) & 1) === 1;
    grid[8][7] = ((fmt >> 6) & 1) === 1;
    grid[8][8] = ((fmt >> 7) & 1) === 1;
    grid[7][8] = ((fmt >> 8) & 1) === 1;
    for (let i = 9; i < 15; i += 1) grid[14 - i][8] = ((fmt >> i) & 1) === 1;
    for (let i = 0; i < 8; i += 1) grid[8][size - 1 - i] = ((fmt >> i) & 1) === 1;
    for (let i = 8; i < 15; i += 1) grid[size - 15 + i][8] = ((fmt >> i) & 1) === 1;
    grid[size - 8][8] = true;
  };

  const evaluatePenalty = (grid: boolean[][]): number => {
    let penalty = 0;
    for (let r = 0; r < size; r += 1) {
      let col = grid[r][0];
      let run = 1;
      for (let c = 1; c < size; c += 1) {
        if (grid[r][c] === col) run += 1;
        else {
          if (run >= 5) penalty += 3 + (run - 5);
          col = grid[r][c];
          run = 1;
        }
      }
      if (run >= 5) penalty += 3 + (run - 5);
    }
    for (let c = 0; c < size; c += 1) {
      let col = grid[0][c];
      let run = 1;
      for (let r = 1; r < size; r += 1) {
        if (grid[r][c] === col) run += 1;
        else {
          if (run >= 5) penalty += 3 + (run - 5);
          col = grid[r][c];
          run = 1;
        }
      }
      if (run >= 5) penalty += 3 + (run - 5);
    }
    for (let r = 0; r < size - 1; r += 1) {
      for (let c = 0; c < size - 1; c += 1) {
        const col = grid[r][c];
        if (col === grid[r][c + 1] && col === grid[r + 1][c] && col === grid[r + 1][c + 1]) {
          penalty += 3;
        }
      }
    }
    let dark = 0;
    for (const row of grid) for (const cell of row) if (cell) dark += 1;
    penalty += Math.floor(Math.abs(dark * 20 - size * size * 10) / (size * size)) * 10;
    return penalty;
  };

  let bestPenalty = Number.MAX_SAFE_INTEGER;
  let bestGrid = base;
  for (let mask = 0; mask < 8; mask += 1) {
    const cand = base.map((row) => [...row]);
    for (let r = 0; r < size; r += 1) {
      for (let c = 0; c < size; c += 1) {
        if (isFunc[r][c]) continue;
        const invert =
          mask === 0
            ? (r + c) % 2 === 0
            : mask === 1
            ? r % 2 === 0
            : mask === 2
            ? c % 3 === 0
            : mask === 3
            ? (r + c) % 3 === 0
            : mask === 4
            ? (Math.floor(r / 2) + Math.floor(c / 3)) % 2 === 0
            : mask === 5
            ? ((r * c) % 2) + ((r * c) % 3) === 0
            : mask === 6
            ? (((r * c) % 2) + ((r * c) % 3)) % 2 === 0
            : (((r + c) % 2) + ((r * c) % 3)) % 2 === 0;
        if (invert) cand[r][c] = !cand[r][c];
      }
    }
    drawFormatBits(cand, mask);
    const p = evaluatePenalty(cand);
    if (p < bestPenalty) {
      bestPenalty = p;
      bestGrid = cand;
    }
  }

  return { version: spec.version, size, modules: bestGrid };
}

export function QrCodeCard({
  value,
  size = 180,
}: {
  value: string;
  size?: number;
}) {
  const matrix = useMemo(() => {
    try {
      return encodeQrMatrix(value);
    } catch {
      return null;
    }
  }, [value]);

  if (!matrix) {
    return (
      <div
        className="rounded-2xl bg-zinc-900 border border-white/10 flex items-center justify-center text-xs text-zinc-400 p-4 text-center"
        style={{ width: size, height: size }}
      >
        QR link ready to copy
      </div>
    );
  }

  const quiet = 2;
  const total = matrix.size + quiet * 2;
  return (
    <div
      className="inline-flex items-center justify-center rounded-2xl bg-white p-2.5 shadow-lg border border-white/20"
      style={{ width: size, height: size }}
    >
      <svg
        viewBox={`0 0 ${total} ${total}`}
        width="100%"
        height="100%"
        shapeRendering="crispEdges"
        aria-label="QR Code"
      >
        <rect x={0} y={0} width={total} height={total} fill="#ffffff" />
        {matrix.modules.map((row, r) =>
          row.map((dark, c) =>
            dark ? (
              <rect
                key={`${r}-${c}`}
                x={c + quiet}
                y={r + quiet}
                width={1}
                height={1}
                fill="#09090b"
              />
            ) : null
          )
        )}
      </svg>
    </div>
  );
}

export function QrCodeModal({
  isOpen,
  onClose,
  title,
  subtitle,
  payload,
  badgeText,
}: {
  isOpen: boolean;
  onClose: () => void;
  title: string;
  subtitle?: string;
  payload: string;
  badgeText?: string;
}) {
  if (!isOpen || typeof document === 'undefined') return null;

  const handleCopy = async () => {
    try {
      await navigator.clipboard.writeText(payload);
      toast.success('Share link copied');
    } catch {
      toast.info(payload);
    }
  };

  return createPortal(
    <div className="fixed inset-0 z-[9999] bg-black/80 backdrop-blur-sm flex items-center justify-center p-4">
      <div className="w-full max-w-sm rounded-2xl bg-zinc-900 border border-white/10 p-6 space-y-4 shadow-2xl text-center">
        <div className="flex items-center justify-between">
          <div className="flex items-center gap-2">
            <QrCode className="w-4 h-4 text-amber-400" />
            <h2 className="text-base font-bold text-white">{title}</h2>
          </div>
          <button
            type="button"
            onClick={onClose}
            className="p-1.5 rounded-full hover:bg-white/10 text-zinc-400 hover:text-white cursor-pointer"
          >
            <X className="w-4 h-4" />
          </button>
        </div>

        {subtitle && <p className="text-xs text-zinc-400">{subtitle}</p>}

        <div className="flex justify-center py-1">
          <QrCodeCard value={payload} size={208} />
        </div>

        {badgeText && (
          <div className="inline-flex px-3.5 py-1 rounded-full bg-zinc-950 border border-white/10 text-xs font-extrabold tracking-[0.22em] text-white">
            {badgeText}
          </div>
        )}

        <div className="flex items-center gap-2 pt-1">
          <button
            type="button"
            onClick={handleCopy}
            className="flex-1 py-2.5 rounded-full bg-white/10 hover:bg-white/20 text-white text-xs font-semibold flex items-center justify-center gap-1.5 cursor-pointer"
          >
            <Copy className="w-3.5 h-3.5" />
            <span>Copy Link</span>
          </button>
          <button
            type="button"
            onClick={onClose}
            className="flex-1 py-2.5 rounded-full bg-white text-zinc-950 text-xs font-bold cursor-pointer"
          >
            Done
          </button>
        </div>
      </div>
    </div>,
    document.body
  );
}
